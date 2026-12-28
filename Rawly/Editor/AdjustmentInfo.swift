import RawlyEngine
import SwiftUI

extension Adjustment {
    var title: LocalizedStringResource {
        switch self {
        case .exposure: "Exposure"
        case .brilliance: "Brilliance"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .contrast: "Contrast"
        case .whites: "Whites"
        case .blacks: "Blacks"
        case .temperature: "Temperature"
        case .tint: "Tint"
        case .vibrance: "Vibrance"
        case .saturation: "Saturation"
        case .texture: "Texture"
        case .clarity: "Clarity"
        case .dehaze: "Dehaze"
        case .sharpening: "Sharpening"
        case .noiseLuminance: "Luminance Noise"
        case .noiseColor: "Color Noise"
        case .vignette: "Vignette"
        case .grain: "Grain"
        case .grainSize: "Grain Size"
        case .grainColor: "Color Grain"
        case .bloom: "Bloom"
        case .halation: "Halation"
        case .fade: "Fade"
        case .oldLens: "Old Lens"
        case .lightLeak: "Light Leak"
        case .dust: "Dust and Scratches"
        }
    }

    var symbol: String {
        switch self {
        case .exposure: "plusminus.circle"
        case .brilliance: "sun.haze"
        case .highlights: "circle.tophalf.filled"
        case .shadows: "circle.bottomhalf.filled"
        case .contrast: "circle.lefthalf.filled"
        case .whites: "sun.max"
        case .blacks: "moon"
        case .temperature: "thermometer.medium"
        case .tint: "drop.halffull"
        case .vibrance: "sparkles"
        case .saturation: "paintpalette"
        case .texture: "square.grid.3x3.fill"
        case .clarity: "diamond"
        case .dehaze: "cloud.fog"
        case .sharpening: "triangle"
        case .noiseLuminance: "circle.dotted"
        case .noiseColor: "circle.hexagongrid"
        case .vignette: "circle.dashed.inset.filled"
        case .grain: "aqi.medium"
        case .grainSize: "circle.grid.3x3"
        case .grainColor: "circle.hexagonpath"
        case .bloom: "light.max"
        case .halation: "sun.max.circle"
        case .fade: "square.stack.3d.down.right"
        case .oldLens: "camera.aperture"
        case .lightLeak: "sun.horizon"
        case .dust: "scribble.variable"
        }
    }

    func label(_ value: Double) -> String {
        self == .exposure ? value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
            : value.rounded().formatted(.number.sign(strategy: range.lowerBound < 0 ? .always(includingZero: false) : .automatic))
    }

    /// Smallest useful change, for keyboards and VoiceOver.
    var step: Double { self == .exposure ? 0.1 : 5 }
}

extension EditorTool {
    var title: LocalizedStringResource {
        switch self {
        case .presets: "Presets"
        case .light: "Light"
        case .color: "Color"
        case .detail: "Detail"
        case .effects: "Effects"
        case .masks: "Masks"
        case .retouch: "Retouch"
        case .layers: "Layers"
        case .crop: "Crop"
        }
    }
    var symbol: String {
        switch self {
        case .presets: "camera.filters"
        case .light: "sun.max"
        case .color: "paintpalette"
        case .detail: "triangle"
        case .effects: "sparkles"
        case .masks: "circle.dashed"
        case .retouch: "bandage"
        case .layers: "square.3.layers.3d"
        case .crop: "crop.rotate"
        }
    }
}
