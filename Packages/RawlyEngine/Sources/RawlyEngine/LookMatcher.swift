import CoreImage
import Foundation
import simd

/// Makes one photo look like another. The result is a normal preset: a curve, color grading and saturation, so every part can be changed afterwards.
public enum LookMatcher {
    /// Where the brightness of both photos is compared.
    static let shares = [0.02, 0.1, 0.25, 0.5, 0.75, 0.9, 0.98]

    struct Measure {
        /// Brightness on the scale of the curves, for every one of `shares`.
        var tones: [Double]
        /// Color cast of shadows, midtones and highlights (Oklab a and b).
        var casts: [SIMD2<Double>]
        /// Typical strength of the colors.
        var chroma: Double
    }

    public static func match(_ reference: BaseImage, onto base: BaseImage, recipe: Recipe, name: String, engine: RenderEngine) -> Preset {
        var start = recipe
        start.look = nil
        start.curves = Curves()
        start.grading = Grading()
        // Only what belongs to one photo or changes no colors.
        for key in Adjustment.Group.effects.adjustments { start[key] = 0 }
        start.masks = []; start.background = nil; start.layers = []
        let wanted = measure(Pipeline.render(reference, Recipe()), engine), before = measure(Pipeline.render(base, start), engine)

        // The more both photos differ, the less of it is copied: a bright beach should not burn out a dark forest.
        let goal = zip(wanted.tones, before.tones).map { new, old in old + (new - old) * 0.8 / (1 + abs(new - old) * 2.2) }
        var look = Recipe(), heights = goal
        func curve() -> [CurvePoint] {
            var points: [CurvePoint] = []
            for (x, y) in zip(before.tones, heights) {
                guard x > 0.015, x < 0.985 else { continue }
                if let last = points.last {
                    guard x - last.x > 0.03 else { continue }
                    // Neither flat nor so steep that noise or steps show.
                    points.append(CurvePoint(x, min(max(y, last.y + (x - last.x) * 0.45), last.y + (x - last.x) * 1.8)))
                } else { points.append(CurvePoint(x, min(max(y, x * 0.45), x * 1.8 + 0.06))) }
            }
            let first = points.first ?? CurvePoint(0, 0), last = points.last ?? CurvePoint(1, 1)
            // Raised blacks and soft whites are part of many looks.
            let black = min(max(wanted.tones[0] - 0.03, 0), 0.14, first.y), white = max(min(max(wanted.tones[6], before.tones[6]) + 0.04, 1), 0.85, last.y)
            return ([CurvePoint(0, black)] + points + [CurvePoint(1, white)]).map { CurvePoint(min(max($0.x, 0), 1), min(max($0.y, 0), 1)) }
        }
        var wheels = [SIMD2<Double>](repeating: .zero, count: 3), saturation = 0.0
        for _ in 0..<6 {
            look.curves[.master] = curve()
            for (zone, vector) in zip([Grading.Zone.shadows, .midtones, .highlights], wheels) {
                let hue = atan2(vector.y, vector.x) * 180 / .pi
                look.grading[keyPath: zone.path] = GradingWheel(hue: hue < 0 ? hue + 360 : hue, amount: min(simd_length(vector) * 1000, 70))
            }
            look[.saturation] = saturation.rounded()
            let now = measure(Pipeline.render(base, preset(look, name).apply(to: start)), engine)
            for i in heights.indices { heights[i] = min(max(heights[i] + (goal[i] - now.tones[i]) * 0.7, 0), 1) }
            for i in 0..<3 {
                let difference = wanted.casts[i] - before.casts[i], cast = before.casts[i] + difference * 0.75 / (1 + simd_length(difference) * 9)
                wheels[i] += (cast - now.casts[i]) * 0.8
                let length = simd_length(wheels[i])
                if length > 0.045 { wheels[i] *= 0.045 / length }
            }
            // A photo without colors gets no invented ones, and a black and white photo takes them away.
            let ratio = (max(wanted.chroma, 0.002) * max(before.chroma, 0.002)).squareRoot() / max(now.chroma, 0.002)
            saturation = wanted.chroma < 0.006 ? -100 : min(max(saturation + log2(ratio) * 20, -45), 25)
        }
        for zone in Grading.Zone.allCases {
            look.grading[keyPath: zone.path].hue = look.grading[keyPath: zone.path].hue.rounded()
            look.grading[keyPath: zone.path].amount = wanted.chroma < 0.006 ? 0 : look.grading[keyPath: zone.path].amount.rounded()
        }
        return preset(look, name)
    }

    private static func preset(_ look: Recipe, _ name: String) -> Preset { Preset(name: name, recipe: look, sections: [.curves, .grading]) }

    static func measure(_ image: CIImage, _ engine: RenderEngine) -> Measure {
        let pixels = AutoAdjust.sample(image, engine).values.filter { $0.w > 0.5 }
        guard !pixels.isEmpty else { return Measure(tones: shares, casts: [.zero, .zero, .zero], chroma: 0) }
        func encoded(_ v: Double) -> Double { let v = min(max(v, 0), 1); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        let colors = pixels.map { SIMD3(Double($0.x), Double($0.y), Double($0.z)) }
        let light = colors.map { encoded(simd_dot($0, WhiteBalance.luma)) }.sorted()
        var sums = [SIMD2<Double>](repeating: .zero, count: 3), weights = [Double](repeating: 1e-9, count: 3), chroma = 0.0
        for color in colors {
            let lab = Oklab.from(color), c = SIMD2(lab.y, lab.z), strength = simd_length(c)
            chroma += strength
            // The same zones as in the kernel `grading`. Vivid things such as a red car say little about the mood.
            func step(_ a: Double, _ b: Double) -> Double { let t = min(max((lab.x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
            let low = 1 - step(0.065, 0.635), high = step(0.395, 0.965) * (1 - low), weight = 1 / (1 + pow(strength / 0.07, 2))
            for (i, zone) in [low, 1 - low - high, high].enumerated() { sums[i] += c * weight * zone; weights[i] += weight * zone }
        }
        return Measure(tones: shares.map { light[min(Int(Double(light.count) * $0), light.count - 1)] },
                       casts: zip(sums, weights).map { $1 < Double(colors.count) * 0.004 ? .zero : $0 / $1 }, chroma: chroma / Double(colors.count))
    }
}
