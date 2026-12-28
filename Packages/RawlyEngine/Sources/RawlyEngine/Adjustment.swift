import Foundation

/// Every slider in the app. The raw value is the stable key in stored recipes: never rename one without a migration.
public enum Adjustment: String, CaseIterable, Sendable, Identifiable {
    case exposure, brilliance, highlights, shadows, contrast, whites, blacks
    case temperature, tint, vibrance, saturation
    case texture, clarity, dehaze, sharpening, noiseLuminance, noiseColor
    case vignette, grain, grainSize, grainColor, bloom, halation, fade, oldLens, lightLeak, dust

    public enum Group: String, CaseIterable, Sendable, Identifiable {
        case light, color, detail, effects
        public var id: String { rawValue }
        public var adjustments: [Adjustment] { Adjustment.allCases.filter { $0.group == self } }
    }

    public var id: String { rawValue }

    public var group: Group {
        switch self {
        case .exposure, .brilliance, .highlights, .shadows, .contrast, .whites, .blacks: .light
        case .temperature, .tint, .vibrance, .saturation: .color
        case .texture, .clarity, .dehaze, .sharpening, .noiseLuminance, .noiseColor: .detail
        case .vignette, .grain, .grainSize, .grainColor, .bloom, .halation, .fade, .oldLens, .lightLeak, .dust: .effects
        }
    }

    /// Exposure is in stops. Most other sliders use -100...100 or 0...100. Effects, clarity and texture go further: 100 is as strong as before, so older edits and presets keep their look. The default is always 0.
    public var range: ClosedRange<Double> {
        switch self {
        case .exposure: -5...5
        case .sharpening, .noiseLuminance, .noiseColor, .grainColor: 0...100
        case .grain, .grainSize, .bloom, .halation, .fade, .oldLens, .dust: 0...200
        // More light would leave nothing of the photo.
        case .lightLeak: 0...150
        case .clarity, .texture: -100...200
        case .vignette: -200...200
        default: -100...100
        }
    }
}
