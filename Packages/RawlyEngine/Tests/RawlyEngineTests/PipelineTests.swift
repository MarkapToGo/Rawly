import CoreImage
import Foundation
import simd
import Testing
@testable import RawlyEngine

@Suite struct PipelineTests {
    @Test func emptyRecipeChangesNothing() {
        let base = Samples.base(width: 64, height: 48)
        let before = Samples.pixels(base.image), after = Samples.pixels(Pipeline.render(base, Recipe()))
        #expect(zip(before, after).allSatisfy { abs($0 - $1).max() < 0.002 })
    }

    @Test func exposureOfOneStopDoublesDarkTones() {
        let base = Samples.base(width: 32, height: 32) { _, _ in [0.1, 0.1, 0.1] }
        var recipe = Recipe()
        recipe[.exposure] = 1
        #expect(abs(Samples.pixels(Pipeline.render(base, recipe))[100].x - 0.2) < 0.002)
    }

    @Test(arguments: Adjustment.allCases) func everySliderWorksAndStaysFinite(_ adjustment: Adjustment) {
        // Noise lets the noise sliders show an effect.
        let base = Samples.base(width: 256, height: 192) { u, v in
            let noise = SIMD3<Double>(sin(u * 9001 + v * 777), cos(u * 5003 - v * 991), sin(v * 7001 + u * 333))
            return Samples.scene(u, v) * (noise * 0.1 + 1)
        }
        for value in [adjustment.range.lowerBound, adjustment.range.upperBound] where value != 0 {
            var recipe = Recipe()
            // Size and color of the grain need grain.
            if [.grainSize, .grainColor].contains(adjustment) { recipe[.grain] = 50 }
            let before = Samples.pixels(Pipeline.render(base, recipe))
            recipe[adjustment] = value
            let after = Samples.pixels(Pipeline.render(base, recipe))
            #expect(after.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            let change = zip(before, after).reduce(Float(0)) { $0 + abs($1.0 - $1.1).max() } / Float(before.count)
            #expect(change > 0.0005, "\(adjustment) at \(value) has no visible effect")
        }
    }

    /// A brighter input must never become darker than a darker input.
    @Test(arguments: [Adjustment.highlights, .shadows, .contrast, .whites, .blacks, .brilliance, .exposure], [-1.0, 1.0])
    func toneNeverInverts(_ adjustment: Adjustment, direction: Double) {
        let base = Samples.base(width: 512, height: 16) { u, _ in SIMD3(repeating: pow(2, -9 + 9 * u)) }
        var recipe = Recipe()
        recipe[adjustment] = direction > 0 ? adjustment.range.upperBound : adjustment.range.lowerBound
        let row = Samples.pixels(Pipeline.render(base, recipe))[(8 * 512)..<(9 * 512)].map(\.x)
        for (a, b) in zip(row, row.dropFirst()) { #expect(b >= a - 0.003) }
    }

    @Test func eyedropperMakesGrayNeutral() throws {
        let cast = SIMD3(0.25, 0.2, 0.14)
        let base = Samples.base(width: 32, height: 32) { _, _ in cast }
        let sampled = Samples.engine.averageColor(base, at: CGPoint(x: 16, y: 16))
        let result = try #require(WhiteBalance.neutralizing(sampled))
        var recipe = Recipe()
        recipe[.temperature] = result.temperature
        recipe[.tint] = result.tint
        let p = Samples.pixels(Pipeline.render(base, recipe))[100]
        #expect(max(p.x, p.y, p.z) - min(p.x, p.y, p.z) < 0.004)
    }

    @Test func colorMatrixMapsWhiteToWhite() {
        let white = Kernels.toLMS * SIMD3(1, 1, 1)
        #expect(abs(white - 1).max() < 0.001)
    }

    @Test func hdrIsKeptOnlyWhenAsked() {
        let base = Samples.base(width: 64, height: 64, headroom: 4) { u, _ in SIMD3(repeating: 4 * u) }
        let peak = { (hdr: Bool) in Samples.pixels(Pipeline.render(base, Recipe(), .init(hdr: hdr))).map(\.x).max()! }
        #expect(peak(true) > 3.5)
        #expect(peak(false) < 1.05)
    }

    /// The preview works on a reduced photo. It must look like the export.
    @Test func previewMatchesExport() {
        let full = Samples.base(width: 2400, height: 1600)
        let factor = 0.25
        let small = full.image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400))
        let preview = BaseImage(image: small, scale: factor, fullSize: full.fullSize, headroom: 1)
        var recipe = Recipe()
        recipe[.exposure] = 0.4; recipe[.highlights] = -60; recipe[.shadows] = 50; recipe[.contrast] = 20
        recipe[.clarity] = 40; recipe[.dehaze] = 20; recipe[.vibrance] = 30; recipe[.temperature] = 15
        recipe[.vignette] = -30; recipe[.bloom] = 30; recipe[.fade] = 10
        recipe.geometry.straighten = 4
        recipe.geometry.crop = CGRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
        let a = Samples.pixels(Pipeline.render(preview, recipe))
        let large = Pipeline.render(full, recipe)
        let reduced = large.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
            .cropped(to: Pipeline.render(preview, recipe).extent)
        let b = Samples.pixels(reduced)
        #expect(a.count == b.count)
        let differences = zip(a, b).map { x, y -> Float in
            let p = simd_max(x, .zero).squareRoot(), q = simd_max(y, .zero).squareRoot()
            return abs(p - q).max()
        }.sorted()
        let mean = differences.reduce(0, +) / Float(differences.count)
        print("preview/export difference: mean \(mean), 99% \(differences[differences.count * 99 / 100])")
        #expect(mean < 0.006)
        #expect(differences[differences.count * 99 / 100] < 0.04)
    }

    @Test func histogramSeesBlackAndWhite() {
        let bins = Samples.engine.histogram(Samples.base(width: 100, height: 100) { u, _ in u < 0.5 ? [0, 0, 0] : [1, 1, 1] }.image)
        #expect(bins[0].x > 0 && bins[255].x > 0 && bins[128].x == 0)
    }
}
