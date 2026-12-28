import Foundation
import simd

/// Temperature and tint as channel gains in the linear working space.
public enum WhiteBalance {
    static let temperatureStops = 0.8
    static let tintStops = 0.25
    static let luma = SIMD3<Double>(0.22897, 0.69174, 0.07929)

    /// Gray keeps its brightness.
    static func gains(temperature: Double, tint: Double) -> SIMD3<Double> {
        let t = temperature / 100 * temperatureStops, u = tint / 100 * tintStops
        let gains = SIMD3(exp2(t + u), exp2(-2 * u), exp2(-t + u))
        return gains / simd_dot(gains, luma)
    }

    /// The sliders that turn the sampled linear color into neutral gray. `nil` when the sample is too dark.
    public static func neutralizing(_ rgb: SIMD3<Double>) -> (temperature: Double, tint: Double)? {
        guard rgb.min() > 1e-4 else { return nil }
        let l = SIMD3(log2(rgb.x), log2(rgb.y), log2(rgb.z))
        let temperature = (l.z - l.x) / (2 * temperatureStops) * 100
        let tint = (l.y - (l.x + l.z) / 2) / (3 * tintStops) * 100
        return (min(max(temperature, -100), 100), min(max(tint, -100), 100))
    }
}
