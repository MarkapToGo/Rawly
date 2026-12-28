import CoreGraphics
import Foundation

/// One tap from the photo to a finished picture: light and color, a look, a cinema crop and light on the subject.
/// The result uses only normal settings, so everything can be changed afterwards.
public enum BetterPhoto {
    public struct Analysis: Sendable {
        public let auto: AutoAdjust.Analysis
        public var finding: Composer.Finding
        /// The outline of the subject, when the system finds one.
        public var outline: MaskShape?
        public var scene: AutoAdjust.Scene { auto.scene }
        public var isNight: Bool { auto.scene == .night || auto.isDark }
        /// The area of the sky, when there is one.
        public var sky: MaskShape?
        /// 0...1, see `SkyFinder.drawing`.
        var skyDrawing = 1.0
        public var hasSubject: Bool { !finding.subjects.isEmpty }
    }

    public struct Options: Hashable, Sendable {
        /// Identifier of a preset. `nil` only corrects the photo.
        public var look: String?
        /// 0...1
        public var strength = 0.8
        public var format = CropFormat.auto
        /// Which of the good crops to use.
        public var framing = 0
        /// Brightens the subject and darkens its surroundings a little, so it stands out.
        public var lightsSubject = true
        /// Deeper color and more drawing in the sky.
        public var enhancesSky = true
        public init() {}
    }

    public static func analyze(_ base: BaseImage, geometry: Geometry, engine: RenderEngine) async -> Analysis {
        async let auto = AutoAdjust.analyze(base, geometry: geometry, engine: engine)
        async let finding = Composer.look(at: base, geometry: geometry, engine: engine)
        var result = await Analysis(auto: auto, finding: finding)
        if [.landscape, .city, .general].contains(result.scene) {
            result.sky = try? await AreaFinder.find(.sky, in: base, engine: engine)
            if let sky = result.sky { result.skyDrawing = SkyFinder.drawing(in: sky, base: base, engine: engine) }
        }
        if let kind = result.finding.subjects.first?.kind {
            // Not available everywhere, for example not in the simulator. Then the soft oval has to do.
            if kind == .face || kind == .body { result.outline = try? await AreaFinder.find(.person, in: base, engine: engine) }
            if result.outline == nil { result.outline = try? await AreaFinder.find(.subject, in: base, engine: engine) }
            // What draws attention is often a wide area. A clear, small subject inside it is the better one.
            if kind == .thing, let outline = result.outline, let box = AreaFinder.bounds(of: outline) {
                var level = geometry
                level.straighten = result.finding.straighten; level.perspectiveVertical = result.finding.vertical
                level.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
                let place = Composer.place(box, in: base, geometry: level)
                // Somebody who reaches into a corner from the side is a passer-by, not the subject.
                let isInCorner = place.maxY > 0.98 && (place.minX < 0.02 || place.maxX > 0.98)
                if !place.isNull, !isInCorner, place.width * place.height < 0.3, place.intersects(result.finding.subjects[0].box) {
                    result.finding.subjects.insert(.init(kind: .thing, box: place, focus: CGPoint(x: place.midX, y: place.midY)), at: 0)
                }
            }
        }
        return result
    }

    /// Looks that suit the scene, the best one first.
    public static func looks(for analysis: Analysis) -> [Preset] {
        let ids = switch analysis.scene {
        case .portrait where analysis.isNight: ["night.night-portrait", "night.city-lights", "cinematic.teal-dusk", "night.clear-night", "mono.noir"]
        case .portrait: ["cinematic.teal-dusk", "film.soft-portrait", "cinematic.golden-hour", "cinematic.pastel-cinema", "mono.silver"]
        case .landscape: ["cinematic.wide-horizon", "cinematic.blockbuster", "cinematic.golden-hour", "cinematic.silent-forest", "mono.dramatic-sky"]
        case .city: ["travel.grand-facade", "travel.old-town", "cinematic.blockbuster", "vintage.cinema-1974", "mono.classic"]
        case .night: ["night.city-lights", "night.clear-night", "night.midnight-blue", "night.wet-asphalt", "mono.noir"]
        case .food: ["film.road-trip", "cinematic.golden-hour", "clean.fine-food", "cinematic.amber-room", "film.warm-print"]
        case .general: ["cinematic.teal-dusk", "cinematic.blockbuster", "film.road-trip", "cinematic.golden-hour", "mono.classic"]
        }
        return Occasion.merge(analysis.auto.occasion, into: ids).compactMap { id in Preset.builtIn.first { $0.id == id } }
    }

    /// The same, without looks that work against the colors of this photo.
    public static func looks(for analysis: Analysis, corrected: Recipe, base: BaseImage, engine: RenderEngine) -> [Preset] {
        AutoAdjust.fitting(looks(for: analysis), analysis.auto, corrected: corrected, base: base, engine: engine, atMost: 2)
    }

    static let surroundings = "better.light", subject = "better.subject", sky = "better.sky"

    /// How many crops there are to choose from.
    public static func framings(_ options: Options, _ analysis: Analysis, geometry: Geometry, source: CGSize) -> Int {
        let frame = geometry.quarterTurns % 2 == 0 ? source : CGSize(width: source.height, height: source.width)
        return Composer.crops(analysis.finding.subjects, frame: frame, format: options.format).count
    }

    /// Light and color of `recipe` without its look. Slow, because it checks the result, so keep it for all options.
    public static func corrected(_ analysis: Analysis, _ recipe: Recipe, base: BaseImage, engine: RenderEngine) -> Recipe {
        AutoAdjust.apply(analysis.auto, to: recipe.withoutLook, base: base, engine: engine)
    }

    public static func apply(_ options: Options, _ analysis: Analysis, corrected: Recipe, to recipe: Recipe, source: CGSize) -> Recipe {
        var result = recipe.withoutLook
        // Own settings in Detail stay.
        func fill(_ key: Adjustment, _ value: Double) { if result[key] == 0 { result[key] = value } }
        if analysis.isNight { fill(.noiseLuminance, 28); fill(.noiseColor, 45); fill(.sharpening, 12) }
        else if analysis.scene == .portrait { fill(.sharpening, 14) }
        else { fill(.texture, 10); fill(.clarity, 8); fill(.sharpening, 14) }
        if let preset = options.look.flatMap({ id in Preset.builtIn.first { $0.id == id } }) {
            result.apply(preset, corrected: corrected, strength: options.strength)
        } else {
            result.paste(corrected, sections: [.light, .color, .detail])
        }
        if options.format != .keep {
            var geometry = result.geometry
            geometry.straighten = analysis.finding.straighten; geometry.perspectiveVertical = analysis.finding.vertical
            let frame = geometry.quarterTurns % 2 == 0 ? source : CGSize(width: source.height, height: source.width)
            let crops = Composer.crops(analysis.finding.subjects, frame: frame, format: options.format)
            if !crops.isEmpty { geometry.crop = crops[options.framing % crops.count] }
            result.geometry = geometry
        }
        result.masks.removeAll { $0.id == surroundings || $0.id == subject || $0.id == sky }
        if options.enhancesSky, let mask = richSky(analysis) { result.masks.append(mask) }
        if options.lightsSubject { result.masks += lights(analysis, result.geometry, source: source) }
        return result
    }

    private static func richSky(_ analysis: Analysis) -> Mask? {
        guard let shape = analysis.sky else { return nil }
        var part = MaskPart(shape: shape)
        part.feather = 8
        var mask = Mask(id: sky, parts: [part])
        // A dark sky keeps its light, a bright one gets its clouds back.
        mask[.exposure] = analysis.auto.isDark ? 0 : -0.25 * analysis.skyDrawing
        mask[.highlights] = (analysis.auto.isDark ? -10 : -30) * analysis.skyDrawing
        mask[.dehaze] = 10 * analysis.skyDrawing
        mask[.clarity] = 10 * analysis.skyDrawing
        mask[.vibrance] = 14
        return mask
    }

    /// Darker surroundings with a soft oval around the subject. With an outline the subject itself gets more light and is never darkened.
    private static func lights(_ analysis: Analysis, _ geometry: Geometry, source: CGSize) -> [Mask] {
        guard let subject = analysis.finding.subjects.first else { return [] }
        var level = geometry
        level.straighten = analysis.finding.straighten; level.perspectiveVertical = analysis.finding.vertical
        level.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        let plan = GeometryPlan(level, source: source), long = max(source.width, source.height)
        let center = plan.sourcePoint(forResult: CGPoint(x: subject.box.midX * plan.frame.width, y: (1 - subject.box.midY) * plan.frame.height))
        var size = CGSize(width: subject.box.width * plan.frame.width / long, height: subject.box.height * plan.frame.height / long)
        if geometry.quarterTurns % 2 == 1 { size = CGSize(width: size.height, height: size.width) }
        var part = MaskPart(shape: .radial(center: CGPoint(x: center.x / source.width, y: center.y / source.height), width: max(size.width * 0.95, 0.22), height: max(size.height * 0.95, 0.22), angle: 0))
        part.feather = 90
        var outline = analysis.outline.map { MaskPart(shape: $0) }
        outline?.feather = 12
        var mask = Mask(id: surroundings, parts: [part] + [outline].compactMap(\.self))
        mask.isInverted = true
        mask[.exposure] = analysis.auto.isDark ? -0.25 : -0.4
        mask[.saturation] = -6
        guard var outline else { return [mask] }
        outline.id = UUID().uuidString
        var bright = Mask(id: Self.subject, parts: [outline])
        bright[.exposure] = analysis.auto.isDark ? 0.15 : 0.22
        bright[.shadows] = 12
        // Structure makes things clear, but skin rough.
        if subject.kind == .face || subject.kind == .body { bright[.vibrance] = 4 } else { bright[.clarity] = 10; bright[.texture] = 10; bright[.vibrance] = 8 }
        return [mask, bright]
    }
}
