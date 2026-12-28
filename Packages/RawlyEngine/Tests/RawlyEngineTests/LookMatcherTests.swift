import CoreImage
import Foundation
@testable import RawlyEngine
import simd
import Testing

@Suite struct LookMatcherTests {
    static func distance(_ a: LookMatcher.Measure, _ b: LookMatcher.Measure) -> (tones: Double, casts: Double) {
        (zip(a.tones, b.tones).map { abs($0 - $1) }.reduce(0, +) / 7, zip(a.casts, b.casts).map { simd_distance($0, $1) }.reduce(0, +) / 3)
    }

    /// The same scene with a known look: the copy has to come close to it.
    @Test(arguments: ["teal", "warm", "faded"]) func findsAKnownLook(_ name: String) {
        var edited = Recipe()
        switch name {
        case "teal": edited.grading.shadows = GradingWheel(hue: 210, amount: 45); edited.grading.highlights = GradingWheel(hue: 70, amount: 35); edited[.contrast] = 30
        case "warm": edited[.temperature] = 40; edited[.exposure] = 0.5
        default: edited[.fade] = 0; edited.curves[.master] = [CurvePoint(0, 0.1), CurvePoint(0.5, 0.5), CurvePoint(1, 0.9)]; edited[.saturation] = -40
        }
        let engine = Samples.engine, base = Samples.base(width: 300, height: 200)
        let reference = BaseImage(image: engine.stored(Pipeline.render(base, edited))!, scale: 1, fullSize: base.fullSize, headroom: 1)
        let preset = LookMatcher.match(reference, onto: base, recipe: Recipe(), name: "x", engine: engine)
        let wanted = LookMatcher.measure(reference.image, engine), before = LookMatcher.measure(Pipeline.render(base, Recipe()), engine)
        let after = LookMatcher.measure(Pipeline.render(base, preset.apply(to: Recipe())), engine)
        let old = Self.distance(before, wanted), new = Self.distance(after, wanted)
        #expect(new.tones < max(old.tones * 0.5, 0.02) && new.casts < max(old.casts * 0.6, 0.006), "\(old) \(new)")
        #expect(abs(after.chroma - wanted.chroma) < max(abs(before.chroma - wanted.chroma), 0.01))
    }

    @Test func copiesBlackAndWhite() {
        let gray = Samples.base(width: 300, height: 200) { u, v in SIMD3(repeating: u * v) }, engine = Samples.engine, base = Samples.base(width: 300, height: 200)
        let preset = LookMatcher.match(gray, onto: base, recipe: Recipe(), name: "x", engine: engine)
        #expect(LookMatcher.measure(Pipeline.render(base, preset.apply(to: Recipe())), engine).chroma < 0.004)
    }

    @Test func curveStaysGentle() {
        let engine = Samples.engine, dark = Samples.base(width: 300, height: 200) { u, _ in SIMD3(repeating: u * 0.02) }, base = Samples.base(width: 300, height: 200)
        let points = LookMatcher.match(dark, onto: base, recipe: Recipe(), name: "x", engine: engine).recipe.curves[.master]
        #expect(zip(points, points.dropFirst()).allSatisfy { $1.x > $0.x && $1.y >= $0.y })
    }
}
