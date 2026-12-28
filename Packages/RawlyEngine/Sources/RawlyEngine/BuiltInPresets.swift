import Foundation

extension Preset {
    public static let builtIn: [Preset] = cinematic + travel + vintage + occasion + night + film + clean + mono

    private static func make(_ group: Group, _ name: String, _ values: [Adjustment: Double] = [:], curve: [(Double, Double)] = [], blue: [(Double, Double)] = [], red: [(Double, Double)] = [], green: [(Double, Double)] = [],
                             mixer: [ColorRange: (Double, Double, Double)] = [:], shadows: (Double, Double)? = nil, mids: (Double, Double)? = nil, highlights: (Double, Double)? = nil,
                             blending: Double = 50, balance: Double = 0) -> Preset {
        var r = Recipe()
        for (key, value) in values { r[key] = value }
        if !curve.isEmpty { r.curves[.master] = curve.map { CurvePoint($0.0, $0.1) } }
        if !blue.isEmpty { r.curves[.blue] = blue.map { CurvePoint($0.0, $0.1) } }
        if !red.isEmpty { r.curves[.red] = red.map { CurvePoint($0.0, $0.1) } }
        if !green.isEmpty { r.curves[.green] = green.map { CurvePoint($0.0, $0.1) } }
        for (key, v) in mixer { r.mixer[key] = MixerValue(hue: v.0, saturation: v.1, luminance: v.2) }
        if let w = shadows { r.grading.shadows = GradingWheel(hue: w.0, amount: w.1) }
        if let w = mids { r.grading.midtones = GradingWheel(hue: w.0, amount: w.1) }
        if let w = highlights { r.grading.highlights = GradingWheel(hue: w.0, amount: w.1) }
        if shadows != nil || mids != nil || highlights != nil { r.grading.blending = blending; r.grading.balance = balance }
        return Preset(id: "\(group.rawValue).\(name.lowercased().replacing(" ", with: "-"))", name: name, group: group, recipe: r, sections: [.curves, .mixer, .grading])
    }

    private static let matte = [(0.0, 0.07), (0.25, 0.26), (0.75, 0.77), (1.0, 0.96)]
    private static let punch = [(0.0, 0.0), (0.25, 0.20), (0.75, 0.80), (1.0, 1.0)]
    private static let soft = [(0.0, 0.03), (0.3, 0.32), (0.75, 0.77), (1.0, 0.98)]
    private static let deep = [(0.0, 0.0), (0.3, 0.22), (0.7, 0.70), (1.0, 0.97)]

    private static let film = [
        make(.film, "Golden Roll", [.vibrance: 10, .grain: 18, .temperature: 8], curve: matte, mixer: [.green: (-20, -20, 0), .orange: (0, 8, 5)], shadows: (200, 10), highlights: (80, 18)),
        make(.film, "Faded Postcard", [.saturation: -18, .fade: 25, .grain: 15], curve: matte, blue: [(0, 0.10), (1, 0.90)], highlights: (90, 12)),
        make(.film, "Coastal", [.vibrance: 8, .grain: 12], curve: soft, mixer: [.blue: (-18, 5, 8), .aqua: (-5, 10, 5), .green: (12, -15, 0)], shadows: (220, 12)),
        make(.film, "Warm Print", [.temperature: 14, .contrast: 8, .grain: 14], curve: soft, mixer: [.yellow: (-10, 5, 0), .blue: (0, -25, -5)], mids: (60, 10)),
        make(.film, "Forest Walk", [.saturation: -6, .grain: 16], curve: matte, mixer: [.green: (18, -25, -12), .yellow: (12, -15, -5)], shadows: (170, 14)),
        make(.film, "Slide", [.vibrance: 22, .contrast: 14, .grain: 6], curve: punch, mixer: [.blue: (0, 12, -12), .red: (0, 8, -5)]),
        make(.film, "Rose Tint", [.tint: 10, .fade: 12, .grain: 14], curve: soft, shadows: (330, 12), highlights: (20, 12)),
        make(.film, "Late Summer", [.temperature: 10, .vibrance: 6, .grain: 20, .bloom: 12], curve: matte, mixer: [.green: (-28, -15, 5)], highlights: (70, 22)),
        make(.film, "Soft Portrait", [.texture: -10, .halation: 12, .grain: 8], curve: cineSoft, mixer: [.orange: (3, -4, 8), .red: (8, -12, 4), .green: (-20, -38, 0), .yellow: (-12, -15, 4), .blue: (-20, -25, 6)], shadows: (205, 12), highlights: (60, 14)),
        make(.film, "Seventies", [.temperature: 10, .saturation: -12, .grain: 24, .fade: 14, .halation: 16], curve: matte, blue: [(0, 0.06), (0.5, 0.46), (1, 0.89)], mixer: [.green: (-55, -25, -4), .blue: (-45, -35, 0), .magenta: (45, -15, 0)], shadows: (50, 18), highlights: (64, 22)),
        make(.film, "Instant", [.fade: 20, .contrast: -6, .grain: 12, .vignette: -14, .bloom: 10], curve: [(0, 0.10), (0.3, 0.31), (0.7, 0.75), (1, 0.93)], mixer: [.blue: (-40, -20, 8), .green: (25, -30, 0)], shadows: (195, 28), highlights: (72, 24)),
        make(.film, "Expired", [.tint: 8, .saturation: -16, .grain: 34, .fade: 16], curve: matte, green: [(0, 0.02), (0.5, 0.47), (1, 0.98)], mixer: [.green: (-40, -30, 0), .blue: (30, -25, 4)], shadows: (300, 26), highlights: (100, 24)),
        make(.film, "Road Trip", [.temperature: 7, .vibrance: 4, .grain: 16, .halation: 20], curve: cine, mixer: [.blue: (-38, -8, -4), .aqua: (-10, 0, 0), .green: (-45, -30, -8), .yellow: (-20, 4, 0), .orange: (0, 10, 4), .magenta: (25, -12, 0)], shadows: (190, 18), highlights: (72, 24)),
        make(.film, "Overcast", [.saturation: -20, .grain: 14], curve: cineSoft, mixer: [.green: (10, -30, -8), .yellow: (-10, -25, 0), .blue: (-15, -15, 4)], shadows: (225, 18), highlights: (95, 8)),
        make(.film, "Sunbleached", [.shadows: 16, .saturation: -22, .temperature: 6, .grain: 12], curve: [(0, 0.08), (0.3, 0.38), (0.7, 0.80), (1, 0.98)], mixer: [.blue: (-45, -25, 12), .green: (-35, -30, 10)], shadows: (200, 16), highlights: (80, 18)),
        make(.film, "Night Bus", [.grain: 28, .halation: 38, .vibrance: 4], curve: cineLow, mixer: [.green: (35, -30, -12), .blue: (-35, -8, -8), .red: (6, 10, 0)], shadows: (185, 34), highlights: (50, 24)),
    ]

    // Film curves: toned blacks, calm midtones and highlights that roll off instead of clipping.
    private static let cine = [(0.0, 0.025), (0.12, 0.085), (0.35, 0.30), (0.65, 0.64), (0.85, 0.82), (1.0, 0.94)]
    private static let cineLow = [(0.0, 0.015), (0.15, 0.08), (0.4, 0.29), (0.7, 0.60), (1.0, 0.90)]
    private static let cineSoft = [(0.0, 0.06), (0.2, 0.19), (0.5, 0.49), (0.8, 0.78), (1.0, 0.93)]
    /// Bright digital green is what looks least like cinema.
    private static let olive: (Double, Double, Double) = (-45, -45, -18)

    /// Hues of the wheels: 30 red, 60 orange, 90 yellow, 145 green, 195 teal, 255 blue, 300 violet, 340 pink.
    private static let cinematic = [
        make(.cinematic, "Teal Dusk", [.vibrance: -6, .halation: 18], curve: cine, mixer: [.green: olive, .yellow: (-30, -20, -5), .blue: (-45, -22, -12), .aqua: (10, -10, -8), .purple: (-40, -45, 0), .magenta: (20, -25, -6), .orange: (0, 12, 4)], shadows: (205, 42), highlights: (65, 30), balance: 10),
        make(.cinematic, "Blockbuster", [.contrast: 8, .clarity: 12, .vignette: -16, .halation: 14], curve: cine, blue: [(0, 0.05), (0.5, 0.48), (1, 0.90)], mixer: [.green: (30, -60, -22), .yellow: (-45, -10, 0), .blue: (-60, -5, -18), .aqua: (0, 10, -12), .purple: (-80, -50, -5), .magenta: (45, -35, -10), .orange: (-5, 22, 6), .red: (12, 6, 0)], shadows: (200, 62), mids: (55, 12), highlights: (62, 40), balance: 5),
        make(.cinematic, "Golden Hour", [.temperature: 14, .bloom: 22, .halation: 28, .vibrance: -4], curve: cineSoft, mixer: [.green: (-60, -35, -8), .yellow: (-25, 0, 0), .blue: (-25, -40, 0), .purple: (30, -30, 5), .magenta: (30, -15, 0)], shadows: (35, 16), mids: (65, 16), highlights: (78, 34)),
        make(.cinematic, "Silent Forest", [.exposure: -0.15, .saturation: -12, .vignette: -24, .halation: 10], curve: cineLow, mixer: [.green: (15, -52, -28), .yellow: (-20, -45, -18), .blue: (-40, -45, -8), .purple: (-50, -60, 0), .magenta: (20, -35, -12), .orange: (0, -8, 0)], shadows: (180, 34), highlights: (90, 14)),
        make(.cinematic, "Nordic", [.temperature: -8, .saturation: -30, .clarity: 8], curve: cineSoft, mixer: [.green: (20, -40, -10), .yellow: (-15, -35, 0), .blue: (-20, -10, -5), .magenta: (0, -20, 0)], shadows: (235, 26), highlights: (215, 10)),
        make(.cinematic, "Desert", [.temperature: 10, .saturation: -8, .halation: 14], curve: cineSoft, blue: [(0, 0.03), (0.5, 0.47), (1, 0.91)], mixer: [.green: (-75, -45, 0), .yellow: (-30, 0, 4), .blue: (-55, -50, 0), .aqua: (-10, -35, 0), .purple: (60, -45, 0), .magenta: (40, -30, 0)], shadows: (185, 16), mids: (52, 14), highlights: (58, 30)),
        make(.cinematic, "Emerald City", [.vibrance: -10, .vignette: -14, .halation: 12], curve: cine, green: [(0, 0.02), (0.5, 0.505), (1, 0.98)], mixer: [.green: (35, -25, -20), .yellow: (10, -30, -8), .blue: (-75, -25, -12), .orange: (-22, 8, 4), .purple: (-80, -55, 0), .magenta: (15, -40, -10)], shadows: (178, 44), highlights: (72, 22)),
        make(.cinematic, "Old Hollywood", [.vibrance: 10, .bloom: 16, .halation: 22, .grain: 10], curve: cine, mixer: [.red: (8, 18, -8), .orange: (-6, 10, 2), .green: (15, -10, -22), .yellow: (-22, 8, -4), .blue: (-42, -14, -16), .purple: (20, -10, -8), .magenta: (35, 5, -12)], shadows: (28, 18), highlights: (78, 26)),
        make(.cinematic, "Pastel Cinema", [.shadows: 18, .saturation: -14, .fade: 12, .bloom: 14], curve: [(0, 0.09), (0.25, 0.30), (0.6, 0.65), (1, 0.95)], mixer: [.green: (30, -30, 16), .yellow: (-15, -15, 10), .blue: (-35, -20, 14), .magenta: (15, -18, 12), .orange: (0, 0, 8)], shadows: (190, 22), highlights: (20, 24)),
        make(.cinematic, "Dust Road", [.temperature: 6, .saturation: -24, .contrast: 6, .grain: 14, .vignette: -12], curve: cine, blue: [(0, 0.05), (0.5, 0.48), (1, 0.92)], mixer: [.green: (-70, -45, -8), .blue: (-40, -40, -6), .purple: (-20, -50, 0), .magenta: (40, -30, -6)], shadows: (75, 22), highlights: (66, 24)),
        make(.cinematic, "Cold Case", [.temperature: -12, .saturation: -28, .clarity: 10, .vignette: -16], curve: cineLow, mixer: [.green: (45, -45, -15), .yellow: (-10, -45, -5), .orange: (0, -10, 2), .blue: (-25, -5, -8), .magenta: (0, -30, -8)], shadows: (225, 44), mids: (215, 10), highlights: (190, 12)),
        make(.cinematic, "Bleached", [.saturation: -52, .contrast: 22, .clarity: 16, .grain: 12], curve: [(0, 0.0), (0.25, 0.17), (0.6, 0.62), (0.85, 0.87), (1, 0.97)], shadows: (215, 16), highlights: (80, 8)),
        make(.cinematic, "Amber Room", [.temperature: 8, .vignette: -30, .halation: 30, .saturation: -8], curve: cineLow, blue: [(0, 0.0), (0.5, 0.46), (1, 0.89)], mixer: [.green: (-85, -50, -14), .yellow: (-35, -5, 0), .blue: (-30, -55, -10), .purple: (70, -55, -5), .magenta: (50, -30, -10)], shadows: (38, 28), highlights: (58, 38)),
        make(.cinematic, "Moonlit", [.exposure: -0.35, .temperature: -20, .saturation: -26, .vignette: -26], curve: cineLow, mixer: [.green: (60, -45, -20), .yellow: (0, -50, -12), .orange: (0, -25, -4), .magenta: (-30, -30, -14)], shadows: (258, 52), mids: (245, 20), highlights: (225, 14)),
        make(.cinematic, "Neon Rain", [.vibrance: 6, .clarity: 8, .halation: 24, .vignette: -14], curve: cine, mixer: [.green: (70, -45, -20), .yellow: (-50, -15, 0), .blue: (15, 5, -10), .aqua: (20, 10, -4), .purple: (15, 12, 0), .magenta: (0, 10, -4)], shadows: (280, 50), mids: (300, 10), highlights: (345, 24)),
        make(.cinematic, "Wide Horizon", [.dehaze: 12, .clarity: 8, .halation: 10], curve: cine, mixer: [.green: (-30, -32, -14), .yellow: (-18, -10, 0), .blue: (-22, -6, -20), .aqua: (8, 0, -12), .purple: (-30, -35, 0), .orange: (0, 10, 2)], shadows: (218, 26), highlights: (62, 22)),
    ]

    /// Made for dark scenes with lamps: strong glow, deep shadows with a color of their own.
    private static let night = [
        // True to life: cleans up noise and calms lamps, without a strong tint.
        make(.night, "Clear Night", [.highlights: -30, .shadows: 14, .noiseLuminance: 24, .noiseColor: 40, .clarity: 8, .halation: 8], curve: cine, mixer: [.yellow: (-12, -18, 0), .orange: (0, -12, 2), .green: (20, -25, -6)], shadows: (235, 14)),
        make(.night, "Night Portrait", [.highlights: -24, .shadows: 16, .noiseLuminance: 30, .noiseColor: 45, .texture: -8, .halation: 18, .vignette: -14], curve: cineSoft, mixer: [.orange: (3, -8, 8), .red: (6, -14, 2), .yellow: (-20, -15, 0), .green: (30, -40, -10)], shadows: (222, 26), highlights: (55, 14)),
        make(.night, "Starry Sky", [.blacks: -10, .whites: 16, .dehaze: 18, .clarity: 14, .noiseLuminance: 18, .noiseColor: 50, .temperature: -10], curve: cine, mixer: [.yellow: (-10, -30, 0), .orange: (0, -20, 0), .purple: (-10, 8, 0), .blue: (6, 6, 0)], shadows: (262, 30), highlights: (230, 8)),
        make(.night, "Wet Asphalt", [.clarity: 14, .halation: 36, .vignette: -18, .saturation: -8, .noiseColor: 30], curve: cineLow, mixer: [.green: (55, -35, -14), .yellow: (-35, 0, 0), .orange: (-6, 14, 4), .blue: (-40, -6, -10), .purple: (-40, -30, -6)], shadows: (205, 54), highlights: (48, 34), balance: -8),
        make(.night, "Concert", [.highlights: -34, .contrast: 8, .halation: 32, .bloom: 14, .noiseLuminance: 26, .noiseColor: 40, .vignette: -16], curve: cineLow, mixer: [.magenta: (0, 8, 0), .blue: (0, 8, -4), .red: (4, -8, -4), .green: (40, -30, -10)], shadows: (290, 28), highlights: (40, 12)),
        make(.night, "Night Snow", [.exposure: 0.15, .highlights: -16, .temperature: -12, .noiseColor: 40, .noiseLuminance: 20, .bloom: 12, .saturation: -12], curve: cineSoft, mixer: [.yellow: (-25, 0, 4), .orange: (0, 10, 6), .blue: (-8, -10, 4)], shadows: (245, 34), highlights: (60, 16)),
        make(.night, "Midnight Blue", [.exposure: -0.2, .halation: 34, .vignette: -20, .saturation: -10], curve: cineLow, mixer: [.green: (70, -40, -16), .yellow: (-25, 0, 4), .orange: (0, 14, 6), .blue: (-12, 0, -8)], shadows: (250, 60), highlights: (65, 26), balance: 10),
        make(.night, "City Lights", [.halation: 45, .bloom: 18, .clarity: 8], curve: cine, mixer: [.green: (40, -40, -12), .blue: (-45, 0, -8), .orange: (-6, 14, 4), .purple: (-30, -20, 0)], shadows: (212, 46), highlights: (55, 34)),
        make(.night, "Sodium Street", [.temperature: 8, .halation: 42, .vignette: -20, .saturation: -12], curve: cineLow, blue: [(0, 0.02), (0.5, 0.44), (1, 0.86)], mixer: [.green: (-85, -40, -12), .yellow: (-45, 0, 0), .blue: (-50, -50, -8), .purple: (60, -50, 0)], shadows: (150, 20), mids: (50, 18), highlights: (56, 46)),
        make(.night, "Electric", [.vibrance: 14, .contrast: 8, .halation: 26, .clarity: 10], curve: cine, mixer: [.green: (80, -20, -10), .yellow: (-60, -10, 0), .blue: (-10, 16, -8), .aqua: (0, 20, 0), .magenta: (-10, 18, -4), .red: (-30, 10, 0)], shadows: (262, 56), highlights: (200, 22)),
        make(.night, "Candlelight", [.temperature: 18, .bloom: 24, .halation: 36, .vignette: -34, .texture: -10], curve: cineLow, mixer: [.green: (-80, -50, -12), .blue: (0, -65, -10), .purple: (70, -50, 0), .orange: (4, 6, 6)], shadows: (28, 30), highlights: (76, 34)),
        make(.night, "Last Train", [.temperature: -4, .saturation: -20, .grain: 18, .halation: 20], curve: cine, green: [(0, 0.03), (0.5, 0.512), (1, 0.97)], mixer: [.orange: (-18, 6, 4), .green: (30, -35, -10), .yellow: (25, -20, 0), .blue: (-60, -25, -8), .magenta: (0, -35, -6)], shadows: (175, 44), highlights: (110, 16)),
        make(.night, "Red Alley", [.exposure: -0.15, .vignette: -28, .halation: 50, .saturation: -10], curve: cineLow, mixer: [.green: (-70, -65, -20), .yellow: (-70, -15, -4), .blue: (30, -50, -14), .aqua: (0, -50, -10), .magenta: (55, 10, -8), .red: (0, 14, -4)], shadows: (18, 48), highlights: (40, 28)),
        make(.night, "After Party", [.vibrance: 8, .bloom: 20, .halation: 30, .grain: 12, .fade: 8], curve: cineSoft, mixer: [.green: (80, -35, -8), .yellow: (-60, -15, 4), .blue: (20, 6, -4), .orange: (-20, 4, 4)], shadows: (310, 48), highlights: (195, 26)),
    ]

    private static let clean = [
        make(.clean, "Pure", [.contrast: 6, .vibrance: 8, .clarity: 5]),
        make(.clean, "Bright Day", [.shadows: 22, .highlights: -12, .vibrance: 14], curve: [(0, 0), (0.5, 0.55), (1, 1)]),
        make(.clean, "Crisp", [.contrast: 12, .texture: 18, .clarity: 12, .sharpening: 20]),
        make(.clean, "Soft Skin", [.texture: -22, .clarity: -8, .shadows: 12], curve: soft, mixer: [.orange: (3, -6, 8), .red: (6, -10, 4)]),
        make(.clean, "Open Shade", [.temperature: 9, .shadows: 26, .vibrance: 10]),
        make(.clean, "Fresh Green", [.vibrance: 10], mixer: [.green: (10, 14, 6), .yellow: (12, 5, 4)]),
        make(.clean, "Blue Sky", [.highlights: -18, .vibrance: 8], mixer: [.blue: (0, 16, -10), .aqua: (6, 10, -5)]),
        make(.clean, "Fine Food", [.temperature: 5, .vibrance: 16, .shadows: 14, .texture: 10], mixer: [.red: (4, 8, 4), .orange: (0, 8, 4), .green: (-6, 5, 0)]),
    ]

    private static let mono = [
        make(.mono, "Classic", [.saturation: -100, .contrast: 12], curve: punch),
        make(.mono, "Silver", [.saturation: -100, .highlights: -10], curve: soft, highlights: (240, 4)),
        make(.mono, "Night Ink", [.saturation: -100, .contrast: 34, .blacks: -25, .grain: 10], curve: deep),
        make(.mono, "Newsprint", [.saturation: -100, .contrast: 20, .grain: 45, .clarity: 15], curve: matte),
        make(.mono, "Paper White", [.saturation: -100, .shadows: 25], curve: [(0, 0.04), (0.5, 0.60), (1, 1)]),
        make(.mono, "Dramatic Sky", [.saturation: -100, .dehaze: 28, .clarity: 28, .vignette: -18], curve: punch),
        make(.mono, "Sepia Dust", [.saturation: -100, .fade: 18, .grain: 18], curve: matte, mids: (75, 26), highlights: (85, 16)),
        make(.mono, "Charcoal", [.saturation: -100, .texture: 25, .fade: 8], curve: deep, shadows: (250, 6)),
        make(.mono, "Noir", [.saturation: -100, .contrast: 26, .vignette: -38, .halation: 0, .bloom: 18, .grain: 16], curve: cineLow),
        make(.mono, "Soft Fog", [.saturation: -100, .clarity: -18, .bloom: 26, .fade: 14], curve: cineSoft, highlights: (240, 5)),
        make(.mono, "Selenium", [.saturation: -100, .contrast: 16, .grain: 10], curve: cine, shadows: (330, 14), highlights: (70, 8)),
        make(.mono, "Blue Hour", [.saturation: -100, .grain: 10, .vignette: -14], curve: cine, shadows: (250, 34), highlights: (235, 12)),
    ]

    /// For cities, buildings and places far from home.
    private static let travel = [
        make(.travel, "Grand Facade", [.clarity: 14, .texture: 10, .highlights: -20, .vignette: -12, .halation: 8], curve: cine, mixer: [.blue: (-30, -18, -14), .aqua: (-8, -10, -6), .green: (-30, -40, -12), .orange: (-4, 10, 6), .yellow: (-18, 0, 4)], shadows: (215, 30), highlights: (68, 26), balance: 5),
        make(.travel, "Old Town", [.temperature: 8, .halation: 20, .grain: 8, .vignette: -14], curve: cineSoft, mixer: [.red: (10, 8, -4), .orange: (4, 14, 4), .yellow: (-20, 6, 2), .green: (-50, -45, -10), .blue: (-28, -35, -4)], shadows: (30, 14), mids: (58, 12), highlights: (72, 24)),
        make(.travel, "Cathedral", [.exposure: -0.1, .clarity: 18, .shadows: 14, .saturation: -14, .vignette: -26, .bloom: 14], curve: cineLow, mixer: [.blue: (-20, -30, -8), .green: (-20, -40, -10), .yellow: (-16, 4, 2)], shadows: (225, 24), highlights: (75, 30), balance: 12),
        make(.travel, "Skyline", [.clarity: 14, .dehaze: 14, .contrast: 6, .vignette: -10], curve: cine, mixer: [.blue: (-22, 10, -18), .aqua: (-12, 0, -10), .green: (15, -45, -14), .orange: (0, 14, 4)], shadows: (220, 40), highlights: (62, 20)),
        make(.travel, "Mediterranean", [.temperature: 5, .vibrance: 14, .highlights: -14], curve: soft, mixer: [.blue: (-14, 20, -10), .aqua: (-10, 18, 0), .orange: (4, 6, 8), .yellow: (-8, 4, 8), .green: (-18, -14, 0)], highlights: (76, 14)),
        make(.travel, "White Marble", [.exposure: 0.12, .saturation: -22, .clarity: 8, .highlights: -22], curve: soft, mixer: [.blue: (-14, -10, -10), .green: (10, -40, 0), .yellow: (-10, -30, 8), .orange: (0, -8, 8)], shadows: (230, 14), highlights: (85, 8)),
        make(.travel, "Sandstone", [.temperature: 12, .clarity: 12, .halation: 12, .vignette: -10], curve: cineSoft, mixer: [.orange: (4, 16, 4), .yellow: (-26, 8, 2), .blue: (-32, -20, -12), .green: (-60, -40, -4), .red: (8, 8, 0)], shadows: (200, 14), mids: (60, 12), highlights: (66, 22)),
        make(.travel, "Rainy City", [.temperature: -8, .saturation: -16, .clarity: 12, .halation: 22, .bloom: 10, .grain: 10, .vignette: -18], curve: cineLow, mixer: [.green: (30, -45, -14), .blue: (-26, -8, -10), .red: (4, 14, 0), .orange: (0, 10, 0)], shadows: (212, 40), highlights: (190, 8)),
        make(.travel, "Harbor", [.dehaze: 8, .clarity: 8, .grain: 6], curve: cine, mixer: [.blue: (-36, -10, -14), .aqua: (-6, 4, -8), .red: (6, 16, -4), .orange: (0, 10, 2), .green: (20, -40, -10)], shadows: (210, 34), highlights: (70, 16)),
        make(.travel, "High Alps", [.temperature: -4, .clarity: 16, .dehaze: 16, .highlights: -24], curve: punch, mixer: [.blue: (-12, 6, -20), .green: (14, -26, -14), .yellow: (-10, -14, 0)], shadows: (225, 18)),
        make(.travel, "Street Market", [.vibrance: 14, .contrast: 8, .grain: 10, .halation: 10], curve: cine, mixer: [.red: (4, 14, 0), .orange: (2, 10, 4), .yellow: (-12, 10, 2), .green: (-16, -10, -6), .blue: (-20, -10, -8)], shadows: (195, 18), highlights: (68, 14)),
        make(.travel, "Last Evening", [.temperature: 10, .halation: 26, .bloom: 16, .vignette: -16, .grain: 8], curve: cineSoft, mixer: [.blue: (-10, -10, -10), .purple: (24, 6, 0), .magenta: (24, 4, 0), .green: (-60, -45, -12), .orange: (-4, 14, 4)], shadows: (300, 20), mids: (45, 10), highlights: (66, 34)),
    ]

    /// The flaws of old cameras and old film: coarse grain, soft corners, light leaks, dust.
    private static let vintage = [
        make(.vintage, "Cinema 1974", [.grain: 42, .grainSize: 30, .grainColor: 25, .halation: 34, .oldLens: 22, .vignette: -22, .fade: 8], curve: cineSoft, blue: [(0, 0.05), (0.5, 0.47), (1, 0.89)], mixer: [.green: (-40, -35, -10), .blue: (-42, -30, -8), .orange: (0, 10, 2), .red: (8, 6, 0)], shadows: (190, 24), highlights: (64, 30)),
        make(.vintage, "Disposable", [.contrast: 12, .vibrance: 8, .grain: 38, .grainSize: 45, .grainColor: 45, .oldLens: 40, .vignette: -30, .halation: 14], curve: [(0, 0.05), (0.25, 0.21), (0.7, 0.75), (1, 0.97)], blue: [(0, 0.05), (0.5, 0.48), (1, 0.93)], green: [(0, 0.02), (0.5, 0.51), (1, 0.98)], mixer: [.red: (4, 12, 0), .green: (12, -10, -8), .blue: (-16, 0, -8)], shadows: (170, 20), highlights: (76, 14)),
        make(.vintage, "Super Eight", [.temperature: 12, .saturation: -6, .grain: 55, .grainSize: 70, .grainColor: 30, .oldLens: 55, .vignette: -46, .lightLeak: 22, .dust: 34, .halation: 24, .fade: 12], curve: matte, blue: [(0, 0.05), (0.5, 0.44), (1, 0.84)], mixer: [.green: (-48, -28, 0), .blue: (-40, -30, 0)], mids: (62, 12), highlights: (72, 24)),
        make(.vintage, "Light Leak", [.temperature: 6, .grain: 26, .grainSize: 25, .lightLeak: 62, .oldLens: 25, .fade: 12, .halation: 16], curve: matte, mixer: [.green: (-30, -25, 0), .blue: (-24, -20, 4)], shadows: (205, 14), highlights: (58, 18)),
        make(.vintage, "Toy Camera", [.contrast: 20, .vibrance: 24, .grain: 30, .grainSize: 40, .oldLens: 75, .vignette: -62, .lightLeak: 14], curve: punch, blue: [(0, 0.12), (0.5, 0.48), (1, 0.86)], red: [(0, 0), (0.25, 0.20), (0.75, 0.81), (1, 1)], green: [(0, 0), (0.25, 0.23), (0.75, 0.79), (1, 1)]),
        make(.vintage, "Digicam 2003", [.contrast: 14, .vibrance: 12, .sharpening: 45, .grain: 22, .grainSize: 12, .grainColor: 90, .highlights: 16, .temperature: -4], curve: punch, mixer: [.blue: (-6, 14, 0), .red: (-4, 10, 0), .green: (6, 8, 0)], shadows: (250, 10)),
        make(.vintage, "Pushed Film", [.exposure: -0.08, .contrast: 24, .saturation: -22, .grain: 68, .grainSize: 38, .grainColor: 35, .halation: 20, .vignette: -20], curve: deep, mixer: [.green: (10, -35, -10), .blue: (-22, -20, -8)], shadows: (200, 20), highlights: (74, 12)),
        make(.vintage, "Holiday Slide 1965", [.temperature: 6, .vibrance: 18, .grain: 24, .grainSize: 25, .oldLens: 30, .vignette: -24, .dust: 16], curve: [(0, 0.02), (0.25, 0.21), (0.7, 0.72), (1, 0.95)], red: [(0, 0.03), (0.5, 0.52), (1, 1)], mixer: [.red: (4, 20, -4), .blue: (-20, 10, -14), .aqua: (-20, 10, -4), .green: (-10, -14, -8), .yellow: (-10, 12, 0)], shadows: (320, 8), highlights: (74, 14)),
        make(.vintage, "Attic Find", [.saturation: -34, .fade: 34, .grain: 34, .grainSize: 42, .oldLens: 42, .vignette: -18, .dust: 52, .lightLeak: 12], curve: matte, blue: [(0, 0.08), (0.5, 0.45), (1, 0.85)], red: [(0, 0.09), (0.5, 0.55), (1, 1)], green: [(0, 0.05), (0.5, 0.50), (1, 0.95)], shadows: (25, 12), highlights: (82, 20)),
        make(.vintage, "Flash Party", [.exposure: 0.15, .contrast: 22, .highlights: 12, .grain: 32, .grainSize: 34, .grainColor: 40, .vignette: -42, .oldLens: 20, .halation: 10], curve: punch, mixer: [.red: (4, 16, 0), .orange: (4, 4, 8), .blue: (-10, 6, -10)], shadows: (165, 18), highlights: (90, 8)),
        make(.vintage, "Newsreel", [.saturation: -100, .contrast: 18, .grain: 58, .grainSize: 55, .oldLens: 45, .vignette: -40, .dust: 60, .bloom: 12], curve: [(0, 0.06), (0.25, 0.21), (0.75, 0.80), (1, 0.94)]),
        make(.vintage, "Box Camera", [.saturation: -100, .contrast: 16, .fade: 14, .grain: 40, .grainSize: 48, .oldLens: 85, .vignette: -50, .dust: 28], curve: matte, shadows: (55, 22), mids: (65, 22), highlights: (80, 18)),
    ]

    private static let occasion = [
        make(.occasion, "Wedding", [.exposure: 0.12, .highlights: -24, .texture: -8, .bloom: 14, .grain: 5], curve: soft, mixer: [.orange: (3, -8, 8), .yellow: (-8, -28, 8), .green: (-16, -42, 4), .blue: (-10, -30, 6), .red: (4, -8, 4)], highlights: (72, 12)),
        make(.occasion, "Birthday", [.temperature: 5, .vibrance: 18, .shadows: 12, .halation: 12], curve: soft, mixer: [.orange: (2, 0, 6), .red: (0, 8, 2), .blue: (-10, 6, 0)], highlights: (65, 12)),
        make(.occasion, "Beach Day", [.exposure: 0.08, .vibrance: 14, .highlights: -20, .dehaze: 6], curve: soft, mixer: [.aqua: (-10, 18, 4), .blue: (-18, 12, -4), .orange: (4, 4, 8), .yellow: (-8, -8, 10)], shadows: (200, 12), highlights: (80, 12)),
        make(.occasion, "Snow Day", [.temperature: 4, .exposure: 0.1, .clarity: 10, .highlights: -18, .vibrance: 8], curve: soft, mixer: [.blue: (-10, -24, 6), .aqua: (0, -20, 4), .red: (0, 14, 0), .orange: (0, 8, 4)], shadows: (225, 14), highlights: (85, 6)),
        make(.occasion, "Sunset", [.temperature: 8, .vibrance: 10, .highlights: -28, .shadows: 10, .bloom: 14, .halation: 16], curve: cine, mixer: [.orange: (-6, 18, 0), .red: (6, 10, 0), .yellow: (-20, 8, 0), .purple: (12, 10, 0), .magenta: (12, 8, 0), .blue: (6, 4, -10)], shadows: (290, 22), highlights: (62, 26)),
        make(.occasion, "Autumn", [.temperature: 8, .clarity: 8, .halation: 10, .vignette: -10], curve: cineSoft, mixer: [.green: (-68, -8, -6), .yellow: (-32, 14, 0), .orange: (-6, 18, 0), .red: (4, 12, -2), .blue: (-20, -30, -4)], shadows: (185, 14), highlights: (68, 18)),
        make(.occasion, "Spring Blossom", [.exposure: 0.1, .vibrance: 8, .texture: -6, .bloom: 16], curve: soft, mixer: [.magenta: (4, 8, 10), .purple: (14, 0, 8), .red: (-10, -4, 8), .green: (-20, -22, 8), .blue: (-12, -14, 10)], highlights: (15, 10)),
        make(.occasion, "Pets", [.shadows: 18, .texture: 16, .clarity: 8, .vibrance: 8], curve: soft, mixer: [.orange: (0, 6, 4), .green: (-14, -30, -8)], highlights: (72, 10)),
        make(.occasion, "Sports", [.contrast: 14, .clarity: 18, .texture: 12, .vibrance: 10, .vignette: -14], curve: punch, mixer: [.green: (10, -22, -12), .blue: (-10, 6, -10)], shadows: (215, 24)),
        make(.occasion, "Newborn", [.exposure: 0.14, .contrast: -10, .texture: -16, .saturation: -10, .temperature: 4], curve: matte, mixer: [.orange: (4, -10, 10), .red: (10, -20, 8), .yellow: (-10, -30, 8), .blue: (-10, -30, 8)], highlights: (60, 12)),
    ]
}
