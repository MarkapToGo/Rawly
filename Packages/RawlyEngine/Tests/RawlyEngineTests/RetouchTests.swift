import CoreImage
import Foundation
import Testing
import simd
@testable import RawlyEngine

@Suite struct RetouchTests {
    /// A smooth gradient with fine texture and one dark spot in the middle.
    private static func color(_ u: Double, _ v: Double, spot: Bool) -> SIMD3<Double> {
        let texture = 1 + 0.05 * sin(u * 160) * sin(v * 160)
        let c = SIMD3(0.2 + 0.3 * u, 0.3 + 0.1 * v, 0.4 - 0.2 * u) * texture
        return spot && hypot(u - 0.5, v - 0.5) < 0.04 ? c * 0.15 : c
    }
    private func photo(_ size: Int = 256, spot: Bool = true) -> BaseImage {
        let b = Samples.base(width: size, height: size) { Self.color($0, $1, spot: spot) }
        return BaseImage(image: b.image, scale: CGFloat(size) / 1024, fullSize: CGSize(width: 1024, height: 1024), headroom: 1)
    }
    private var stroke: BrushStroke {
        var s = BrushStroke(radius: 0.06, hardness: 0.8)
        s.add(CGPoint(x: 0.5, y: 0.5))
        return s
    }
    private func error(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>], _ size: Int) -> Float {
        var worst: Float = 0
        for y in size * 42 / 100..<size * 58 / 100 { for x in size * 42 / 100..<size * 58 / 100 { worst = max(worst, simd_reduce_max(simd_abs(a[y * size + x] - b[y * size + x]))) } }
        return worst
    }

    @Test func opensStoredVersion4() throws {
        let json = #"{"version":4,"values":{},"retouch":[{"id":"a","mode":"heal","offset":[0.1,-0.05],"opacity":80,"stroke":{"points":[0.5,0.5,1],"radius":0.02,"hardness":0.8,"strength":1,"isErasing":false}}]}"#
        let recipe = try RecipeCoder.decode(Data(json.utf8))
        #expect(recipe.retouch.first?.offset == CGPoint(x: 0.1, y: -0.05) && recipe.retouch.first?.opacity == 80 && !recipe.isIdentity)
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    @Test func healRemovesTheSpot() throws {
        let base = photo(), clean = Samples.pixels(photo(spot: false).image), dirty = Samples.pixels(base.image)
        let start = ContinuousClock.now
        let offset = try #require(Retoucher.findSource(for: stroke, mode: .heal, in: base, engine: Samples.engine))
        print("SEARCH", ContinuousClock.now - start)
        #expect(hypot(offset.x, offset.y) > 0.1)
        var recipe = Recipe()
        recipe.retouch = [RetouchSpot(mode: .heal, stroke: stroke, offset: offset)]
        let healed = Samples.pixels(Pipeline.render(base, recipe))
        #expect(error(dirty, clean, 256) > 0.2)
        #expect(error(healed, clean, 256) < 0.06, "\(error(healed, clean, 256))")
        // Everything outside stays the same, except for the rounding to 16 bit.
        for i in [20 * 256 + 20, 128 * 256 + 230, 100 * 256 + 128] { #expect(simd_reduce_max(simd_abs(healed[i] - dirty[i])) < 0.0003) }
    }

    /// The source is much darker. Clone copies it, heal keeps the light of the surroundings.
    @Test func healKeepsTheLight() {
        let base = Samples.base(width: 256, height: 256) { u, _ in SIMD3(repeating: u < 0.7 ? 0.4 : 0.1) }
        func center(_ mode: RetouchSpot.Mode) -> Float {
            var recipe = Recipe()
            recipe.retouch = [RetouchSpot(mode: mode, stroke: stroke, offset: CGPoint(x: 0.35, y: 0))]
            return Samples.pixels(Pipeline.render(base, recipe))[128 * 256 + 128].x
        }
        #expect(abs(center(.clone) - 0.1) < 0.01, "\(center(.clone))")
        #expect(abs(center(.heal) - 0.4) < 0.02, "\(center(.heal))")
    }

    @Test func offsetPointsTheRightWay() {
        let base = Samples.base(width: 128, height: 128) { u, v in SIMD3(u, v, 0) }
        var recipe = Recipe()
        recipe.retouch = [RetouchSpot(mode: .clone, stroke: stroke, offset: CGPoint(x: 0.25, y: 0.25))]
        // `v` counts from the top in this sample, offsets from the bottom.
        let p = Samples.pixels(Pipeline.render(base, recipe))[64 * 128 + 64], q = Samples.pixels(base.image)[32 * 128 + 96]
        #expect(simd_reduce_max(simd_abs(p - q)) < 0.01, "\(p) \(q)")
    }

    @Test func spotsBuildOnEachOther() {
        let base = photo()
        let one = RetouchSpot(mode: .heal, stroke: stroke, offset: CGPoint(x: 0.2, y: 0)), two = RetouchSpot(mode: .clone, stroke: stroke, offset: CGPoint(x: 0, y: 0.2))
        _ = Retoucher.apply([one], to: base)
        let stepwise = Samples.pixels(Retoucher.apply([one, two], to: base).image)
        Retoucher.clearCaches()
        #expect(Samples.pixels(Retoucher.apply([one, two], to: base).image) == stepwise)
        #expect(Retoucher.apply([], to: base).id == base.id)
    }

    @Test func forgetsAPhoto() {
        let base = photo()
        weak var kept: CIImage?
        autoreleasepool {
            let result = Retoucher.apply([RetouchSpot(mode: .clone, stroke: stroke, offset: CGPoint(x: 0.2, y: 0))], to: base)
            kept = result.image
            Retoucher.forget(base)
        }
        #expect(kept == nil)
    }

    @Test func previewAndExportAgree() {
        var recipe = Recipe()
        recipe.retouch = [RetouchSpot(mode: .heal, stroke: stroke, offset: CGPoint(x: 0.2, y: 0.1))]
        func smooth(_ size: Int) -> [SIMD4<Float>] {
            let b = Samples.base(width: size, height: size) { u, v in SIMD3(0.2 + 0.3 * u, 0.3 + 0.1 * v, 0.3) * (hypot(u - 0.5, v - 0.5) < 0.04 ? 0.2 : 1) }
            return Samples.pixels(Pipeline.render(BaseImage(image: b.image, scale: CGFloat(size) / 1024, fullSize: CGSize(width: 1024, height: 1024), headroom: 1), recipe))
        }
        let large = smooth(1024), small = smooth(256)
        var worst: Float = 0
        for y in stride(from: 90, to: 166, by: 4) { for x in stride(from: 90, to: 166, by: 4) { worst = max(worst, simd_reduce_max(simd_abs(large[(y * 4 + 2) * 1024 + x * 4 + 2] - small[y * 256 + x]))) } }
        #expect(worst < 0.03, "\(worst)")
    }
}
