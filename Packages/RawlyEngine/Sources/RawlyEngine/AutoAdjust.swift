import CoreImage
import Foundation
import Vision
import simd

/// Looks at a photo and moves the normal sliders. Every value stays visible and editable.
public enum AutoAdjust {
    public enum Scene: String, CaseIterable, Sendable { case portrait, landscape, city, night, food, general }

    /// Brightness in stops above or below middle gray.
    struct Statistics: Sendable {
        var p1 = 0.0, p5 = 0.0, p50 = 0.0, p95 = 0.0, p99 = 0.0
        var chroma = 0.0
        /// Share of pixels with a channel at the limit.
        var clipped = 0.0
        /// Darkest channel in the clearest tenth: haze lifts it.
        var haze = 0.0
        /// Fine differences in dark, even areas.
        var noise = 0.0
        /// Average color of the nearly gray pixels in the dark and in the bright half.
        var grays: [SIMD3<Double>] = []
    }

    public struct Analysis: Sendable {
        public let scene: Scene
        let statistics: Statistics
        let face: Double?
        let isDark: Bool
        let isBright: Bool
        let isEvening: Bool
        public var occasion: Occasion? = nil
    }

    // MARK: Analysis

    public static func analyze(_ base: BaseImage, geometry: Geometry, engine: RenderEngine) async -> Analysis {
        var plain = Recipe()
        plain.geometry = geometry
        let image = Pipeline.render(base, plain)
        let pixels = sample(image, engine)
        var s = statistics(pixels.values)
        s.noise = noise(image, engine)
        let factor = min(768 / max(image.extent.width, image.extent.height), 1)
        let small = image.transformed(by: .init(scaleX: factor, y: factor))
        var faces: [CGRect] = [], labels: [String: Float] = [:]
        if let cg = engine.context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) {
            async let found = try? DetectFaceRectanglesRequest().perform(on: cg)
            async let classes = try? ClassifyImageRequest().perform(on: cg)
            faces = (await found ?? []).filter { $0.confidence > 0.5 && $0.boundingBox.height > 0.04 }.map { $0.boundingBox.cgRect }
            for item in await classes ?? [] where item.confidence > 0.2 { labels[item.identifier] = item.confidence }
        }
        var face: Double?
        if let largest = faces.max(by: { $0.width * $0.height < $1.width * $1.height }) {
            // The middle of the face, without hair and background.
            let area = largest.insetBy(dx: largest.width * 0.25, dy: largest.height * 0.25)
            let values = pixels.values.enumerated().filter { i, _ in
                area.contains(CGPoint(x: (Double(i % pixels.width) + 0.5) / Double(pixels.width), y: 1 - (Double(i / pixels.width) + 0.5) / Double(pixels.values.count / pixels.width)))
            }.map { stops($0.element) }.sorted()
            if !values.isEmpty { face = values[values.count / 2] }
        }
        // A dark photo with real lights is meant to be dark. A flat dark photo is underexposed.
        let isDark = s.p50 < -3.2 && s.p99 - s.p50 > 3.5, isBright = s.p50 > 1.1 && s.p5 > -1.5
        func has(_ words: [String]) -> Bool { labels.keys.contains { key in words.contains { key.contains($0) } } }
        let scene: Scene = face != nil ? .portrait : isDark || has(["night"]) ? .night : has(["food", "dessert", "fruit", "drink", "meal"]) ? .food
            : has(["building", "architecture", "skyscraper", "tower", "castle", "church", "cathedral", "monument", "bridge", "cityscape", "street", "temple", "palace", "dome", "ruins", "lighthouse", "arch", "portal", "stairs", "statue", "museum"]) ? .city
            : has(["landscape", "mountain", "ocean", "beach", "forest", "sky", "sunset", "hill", "lake", "waterfall"]) ? .landscape : .general
        return Analysis(scene: scene, statistics: s, face: face, isDark: isDark, isBright: isBright, isEvening: has(["sunset", "sunrise"]), occasion: Occasion.find(labels, scene: scene))
    }

    /// The lower quarter of many small patches: even areas, where fine differences are noise and not structure.
    private static func noise(_ image: CIImage, _ engine: RenderEngine) -> Double {
        let side = 16, columns = 12, rows = 8, e = image.extent
        guard e.width > 600, e.height > 400 else { return 0 }
        var found: [Double] = []
        for i in 0..<columns * rows {
            let x = e.minX + (e.width - Double(side)) * (Double(i % columns) + 0.5) / Double(columns), y = e.minY + (e.height - Double(side)) * (Double(i / columns) + 0.5) / Double(rows)
            var pixels = [SIMD4<Float>](repeating: .zero, count: side * side)
            engine.context.render(image, toBitmap: &pixels, rowBytes: side * 16, bounds: CGRect(x: x.rounded(), y: y.rounded(), width: Double(side), height: Double(side)), format: .RGBAf, colorSpace: Pipeline.workingSpace)
            let light = pixels.map { max(Double($0.y), 0).squareRoot() }
            var sum = 0.0
            for y in 1..<side - 1 { for x in 1..<side - 1 { let i = y * side + x, d = light[i] - (light[i - 1] + light[i + 1] + light[i - side] + light[i + side]) / 4; sum += d * d } }
            let deviation = (sum / Double((side - 2) * (side - 2))).squareRoot()
            if light.reduce(0, +) / Double(light.count) > 0.02 { found.append(deviation) }
        }
        guard found.count > 12 else { return 0 }
        return found.sorted()[found.count / 5]
    }

    static func stops(_ p: SIMD4<Float>) -> Double {
        log2(max(simd_dot(SIMD3(Double(p.x), Double(p.y), Double(p.z)), WhiteBalance.luma), 1e-5) / 0.18)
    }

    static func sample(_ image: CIImage, _ engine: RenderEngine) -> (values: [SIMD4<Float>], width: Int) {
        let factor = min(256 / max(image.extent.width, image.extent.height), 1)
        let small = image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
        let w = max(Int(image.extent.width * factor), 1), h = max(Int(image.extent.height * factor), 1)
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        engine.context.render(small, toBitmap: &pixels, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        return (pixels, w)
    }

    static func statistics(_ pixels: [SIMD4<Float>]) -> Statistics {
        guard !pixels.isEmpty else { return Statistics() }
        let sorted = pixels.map(stops).sorted()
        func percentile(_ p: Double) -> Double { sorted[min(Int(Double(sorted.count) * p), sorted.count - 1)] }
        var s = Statistics(p1: percentile(0.01), p5: percentile(0.05), p50: percentile(0.5), p95: percentile(0.95), p99: percentile(0.99))
        var grays = [SIMD3<Double>.zero, .zero], counts = [0.0, 0.0]
        for p in pixels {
            let rgb = SIMD3(Double(p.x), Double(p.y), Double(p.z)), lab = Oklab.from(rgb), chroma = hypot(lab.y, lab.z)
            s.chroma += chroma
            if rgb.max() >= 0.995 { s.clipped += 1 }
            if chroma < 0.055, lab.x > 0.25, lab.x < 0.95 { let half = stops(p) < s.p50 ? 0 : 1; grays[half] += rgb; counts[half] += 1 }
        }
        let count = Double(pixels.count)
        s.chroma /= count
        let darkest = pixels.map { Double(max(min($0.x, $0.y, $0.z), 0)) }.sorted()
        s.haze = darkest[darkest.count / 10]
        s.clipped /= count
        if counts.allSatisfy({ $0 > count * 0.04 }) { s.grays = [grays[0] / counts[0], grays[1] / counts[1]] }
        return s
    }

    // MARK: Sliders

    /// Sets only the sliders of the given sections. Sharpness, texture, effects and crop are never touched.
    public static func apply(_ analysis: Analysis, to recipe: Recipe, groups: Set<Adjustment.Group> = [.light, .color, .detail], base: BaseImage, engine: RenderEngine) -> Recipe {
        var result = recipe
        if groups.contains(.light) {
            result.reset(.light)
            light(analysis, &result)
            // Check the real result and step back while highlights get lost.
            for _ in 0..<5 {
                // White text on top is not a lost highlight.
                var plain = result
                plain.layers = []
                let rendered = statistics(sample(Pipeline.render(base, plain), engine).values)
                guard rendered.clipped > analysis.statistics.clipped + 0.01 else { break }
                result[.whites] = max(result[.whites] - 10, 0)
                result[.highlights] -= 12
                result[.exposure] = result[.exposure] > 0 ? max(result[.exposure] - 0.15, 0) : result[.exposure]
            }
        }
        if groups.contains(.color) {
            result.reset(.color)
            color(analysis, &result)
        }
        if groups.contains(.detail) { detail(analysis, &result) }
        return result
    }

    private static func light(_ a: Analysis, _ r: inout Recipe) {
        let s = a.statistics
        // Dark and bright scenes keep most of their mood.
        let trust = a.isDark ? 0.08 : a.isBright ? 0.15 : 0.55
        let distance = -0.7 - s.p50
        // Lifting helps more often than darkening: a bright photo is mostly meant to be bright.
        let calmZone = distance > 0 ? 0.25 : 1.1
        var exposure = abs(distance) < calmZone ? 0 : (distance - (distance > 0 ? calmZone : -calmZone)) * trust
        // Lift a face only when it lies in deep shadow. Skin tones are never pushed to one common brightness.
        if let face = a.face, face + exposure < -2.2 { exposure += min(-2.2 - face - exposure, 0.8) }
        // At night the sky may stay black, but a lit building has to be visible.
        if a.isDark { exposure += min(max((0.7 - s.p99 - exposure) * 0.7, 0), 1) }
        exposure = min(max(exposure, -1), 1.6)
        if exposure > 0 { exposure = max(min(exposure, 3.0 - s.p99), 0) }
        r[.exposure] = (exposure * 20).rounded() / 20

        let calm = a.isDark ? 0.35 : 1.0
        func set(_ key: Adjustment, _ value: Double) { r[key] = value.rounded() }
        set(.highlights, -min(max((s.p99 + exposure - 2.05) * 40, 0), 60))
        set(.shadows, min(max((-3.6 - s.p5 - exposure) * 12, 0), 40) * calm)
        if !a.isDark { set(.whites, min(max((1.8 - s.p99 - exposure) * 20, 0), 30)) }
        if !a.isBright { set(.blacks, -min(max((s.p1 + exposure + 5) * 9, 0), 25)) }
        // Bright sky over a dark street: open both ends locally instead of flattening the whole photo.
        if s.p95 - s.p5 > 5.5 { set(.brilliance, min((s.p95 - s.p5 - 5.5) * 7, 16) * calm) }
        set(.contrast, (a.scene == .portrait ? 0.6 : 1) * min(max((6 - (s.p95 - s.p5)) * 7, 9), 24) * calm)
    }

    /// Haze, flat structure and noise. Sharpness and texture stay as I set them.
    private static func detail(_ a: Analysis, _ r: inout Recipe) {
        let s = a.statistics
        for key in [Adjustment.dehaze, .clarity, .noiseLuminance, .noiseColor] { r[key] = 0 }
        if !a.isDark, !a.isEvening, a.scene != .portrait { r[.dehaze] = min(max((s.haze - 0.05) * 260, 0), 24).rounded() }
        switch a.scene {
        case .city: r[.clarity] = 16
        case .landscape: r[.clarity] = 14
        case .food, .general: r[.clarity] = 8
        case .portrait, .night: break
        }
        if s.noise > 0.012 {
            let amount = min((s.noise - 0.012) * 1800, 35)
            r[.noiseLuminance] = (amount * 0.7).rounded(); r[.noiseColor] = amount.rounded()
        }
    }

    private static func color(_ a: Analysis, _ r: inout Recipe) {
        let s = a.statistics
        let room = a.scene == .portrait ? 12.0 : 30.0
        r[.vibrance] = min(max((0.14 - s.chroma) * 300, a.scene == .portrait ? 2 : 5), room).rounded()
        // Remove a part of a color cast. A real cast colors dark and bright areas alike. Evening light does not: it is part of the scene.
        let neutral = s.grays.compactMap { WhiteBalance.neutralizing($0) }
        if !a.isDark, !a.isEvening, neutral.count == 2 {
            func shared(_ a: Double, _ b: Double) -> Double { a * b <= 0 ? 0 : abs(a) < abs(b) ? a : b }
            let limit = a.scene == .portrait ? 8.0 : 18.0
            func part(_ v: Double) -> Double { abs(v) < 4 ? 0 : min(max(v * 0.5, -limit), limit).rounded() }
            r[.temperature] = part(shared(neutral[0].temperature, neutral[1].temperature))
            r[.tint] = part(shared(neutral[0].tint, neutral[1].tint))
        }
    }

    // MARK: Looks

    /// Eight finished versions that suit the scene.
    public static func looks(for scene: Scene, occasion: Occasion? = nil) -> [Preset] {
        let ids = switch scene {
        case .portrait: ["film.soft-portrait", "clean.soft-skin", "cinematic.teal-dusk", "cinematic.golden-hour", "film.golden-roll", "cinematic.pastel-cinema", "vintage.disposable", "mono.silver"]
        case .landscape: ["cinematic.wide-horizon", "cinematic.blockbuster", "cinematic.golden-hour", "clean.blue-sky", "cinematic.silent-forest", "film.road-trip", "vintage.cinema-1974", "mono.dramatic-sky"]
        case .city: ["travel.grand-facade", "travel.old-town", "vintage.cinema-1974", "travel.skyline", "cinematic.blockbuster", "travel.last-evening", "vintage.super-eight", "mono.classic"]
        case .night: ["night.city-lights", "night.midnight-blue", "cinematic.neon-rain", "night.electric", "film.night-bus", "cinematic.moonlit", "night.sodium-street", "mono.noir"]
        case .food: ["clean.fine-food", "clean.bright-day", "film.warm-print", "clean.crisp", "film.late-summer", "film.road-trip", "cinematic.golden-hour", "cinematic.amber-room"]
        case .general: ["clean.pure", "cinematic.teal-dusk", "cinematic.blockbuster", "film.golden-roll", "film.road-trip", "cinematic.pastel-cinema", "vintage.cinema-1974", "mono.classic"]
        }
        return Occasion.merge(occasion, into: ids).compactMap { id in Preset.builtIn.first { $0.id == id } }
    }

    /// The eight looks that suit this photo. Each one is tried on a small copy: a look that turns a blue sky gray or gray clouds yellow makes room for a better one.
    public static func looks(for analysis: Analysis, corrected: Recipe, base: BaseImage, engine: RenderEngine) -> [Preset] {
        fitting(looks(for: analysis.scene, occasion: analysis.occasion), analysis, corrected: corrected, base: base, engine: engine, atMost: 3)
    }

    /// Replaces the looks that suit the photo least, so there is still something bold to choose from.
    static func fitting(_ usual: [Preset], _ analysis: Analysis, corrected: Recipe, base: BaseImage, engine: RenderEngine, atMost: Int) -> [Preset] {
        // In the evening and at night strange colors are part of the picture.
        guard !analysis.isEvening, analysis.scene != .night, analysis.scene != .portrait, analysis.scene != .food, analysis.occasion != .sunset, let small = engine.reduced(base, longEdge: 256) else { return usual }
        let before = tones(sample(Pipeline.render(small, corrected), engine).values)
        let blue = before.indices.filter { before[$0].y < -0.05 && before[$0].x > 0.45 }, gray = before.indices.filter { abs(before[$0].y) < 0.035 && abs(before[$0].z) < 0.03 && before[$0].x > 0.6 }
        let hasBlue = blue.count * 12 > before.count, hasGray = gray.count * 6 > before.count
        guard hasBlue || hasGray else { return usual }
        func mean(_ list: [Int], _ values: [SIMD3<Float>]) -> Float { list.reduce(0) { $0 + values[$1].y } / Float(max(list.count, 1)) }
        /// Above 1 the look works against the photo.
        func harm(_ preset: Preset) -> Float {
            var recipe = preset.apply(to: corrected)
            // Grain and light leaks say nothing about the colors.
            for adjustment in [Adjustment.grain, .lightLeak, .dust] { recipe[adjustment] = 0 }
            let after = tones(sample(Pipeline.render(small, recipe), engine).values)
            guard after.count == before.count else { return 0 }
            let lost = hasBlue ? (1 - mean(blue, after) / mean(blue, before)) / 0.55 : 0, tint = hasGray ? (mean(gray, after) - mean(gray, before)) / 0.045 : 0
            return max(lost, tint)
        }
        let more = switch analysis.scene {
        case .city: ["clean.blue-sky", "film.overcast", "clean.crisp", "cinematic.nordic", "film.coastal"]
        case .landscape: ["film.coastal", "clean.fresh-green", "film.overcast", "cinematic.nordic", "clean.crisp"]
        default: ["clean.crisp", "clean.fresh-green", "film.overcast", "film.coastal"]
        }
        // The last one is black and white and fits everywhere.
        let colored = usual.dropLast(), rated = colored.map { ($0, harm($0)) }
        let worst = rated.filter { $0.1 > 1 }.sorted { $0.1 > $1.1 }.prefix(atMost).map(\.0.id)
        guard !worst.isEmpty else { return usual }
        let extra = more.compactMap { id in Preset.builtIn.first { $0.id == id } }.filter { !usual.contains($0) && harm($0) <= 1 }.prefix(worst.count)
        let good = rated.filter { $0.1 <= 1 }.map(\.0) + extra
        // The bold ones follow after those that suit the photo.
        return Array((good + rated.filter { $0.1 > 1 }.sorted { $0.1 < $1.1 }.map(\.0)).prefix(colored.count)) + usual.suffix(1)
    }

    /// Brightness, blue (below zero) to yellow, green (below zero) to red, about as the eye sees them.
    private static func tones(_ pixels: [SIMD4<Float>]) -> [SIMD3<Float>] {
        pixels.map { p in
            let r = cbrt(max(p.x, 0)), g = cbrt(max(p.y, 0)), b = cbrt(max(p.z, 0))
            return SIMD3(g * 0.6 + r * 0.3 + b * 0.1, (r + g) / 2 - b, r - g)
        }
    }
}
