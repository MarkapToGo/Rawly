import CoreGraphics
import Foundation

/// A non-destructive edit. Photos and video clips share this format.
/// Only values that differ from the default are stored.
public struct Recipe: Hashable, Sendable {
    public static let currentVersion = 8

    /// Keyed by `Adjustment.rawValue`. Keys written by a newer app version are kept.
    public private(set) var values: [String: Double] = [:]
    public var curves = Curves()
    public var mixer = ColorMixer()
    public var grading = Grading()
    /// The preset in use, so its strength can change later and another preset replaces it.
    public internal(set) var look: AppliedLook?
    public var masks: [Mask] = []
    public var retouch: [RetouchSpot] = []
    public var geometry = Geometry()
    public var raw = RawOptions()
    /// The part of a video that is kept. `nil` keeps everything.
    public var clip: ClipRange?
    /// `nil` keeps the background of the photo.
    public var background: Background?
    /// Improvements of the faces.
    public var portrait: Portrait?
    public var sky: Sky?
    /// On top of the finished photo, the first one is the lowest.
    public var layers: [Layer] = []
    /// What layers behind the subject leave free.
    public var layerSubject: MaskShape?
    /// Only for videos.
    public var motion: Motion?
    /// Noise reduction by the model, 0...100.
    public var cleaning = 0.0

    public init() {}

    public subscript(_ adjustment: Adjustment) -> Double {
        get { values[adjustment.rawValue] ?? 0 }
        set {
            let range = adjustment.range
            let value = newValue.isFinite ? min(max(newValue, range.lowerBound), range.upperBound) : 0
            values[adjustment.rawValue] = value == 0 ? nil : value
        }
    }

    public var isIdentity: Bool { values.isEmpty && curves.isIdentity && mixer.isIdentity && grading.isIdentity && masks.isEmpty && retouch.isEmpty && background == nil && portrait == nil && sky == nil && cleaning == 0 && layers.isEmpty && motion?.isIdentity ?? true && geometry.isIdentity && raw.lensCorrection == nil && clip == nil }

    public mutating func reset(_ group: Adjustment.Group) {
        for adjustment in group.adjustments { self[adjustment] = 0 }
    }
}

public struct Geometry: Codable, Hashable, Sendable {
    /// Clockwise quarter turns, 0...3.
    public var quarterTurns = 0
    public var isFlipped = false
    /// Degrees, -45...45. Positive turns the photo clockwise.
    public var straighten = 0.0
    /// -100...100
    public var perspectiveVertical = 0.0
    public var perspectiveHorizontal = 0.0
    /// -100...100. Positive straightens lines that a wide lens bends outwards, negative those bent inwards.
    public var lensCurve = 0.0
    /// Unit rectangle in the straightened frame, origin at the top left.
    public var crop = CGRect(x: 0, y: 0, width: 1, height: 1)

    public init() {}
    public var isIdentity: Bool { self == Geometry() }

    public mutating func rotateClockwise() {
        quarterTurns = (quarterTurns + 1) % 4
        crop = CGRect(x: 1 - crop.maxY, y: crop.minX, width: crop.height, height: crop.width)
        (perspectiveVertical, perspectiveHorizontal) = (perspectiveHorizontal, -perspectiveVertical)
    }

    public mutating func flipHorizontally() {
        // The flip runs before the turns, so a sideways photo needs two more turns to mirror left and right.
        isFlipped.toggle()
        if quarterTurns % 2 == 1 { quarterTurns = (quarterTurns + 2) % 4 }
        straighten = -straighten
        perspectiveHorizontal = -perspectiveHorizontal
        crop.origin.x = 1 - crop.maxX
    }
}

extension Geometry {
    private enum Key: String, CodingKey { case quarterTurns, isFlipped, straighten, perspectiveVertical, perspectiveHorizontal, lensCurve, crop }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        quarterTurns = try c.decode(Int.self, forKey: .quarterTurns)
        isFlipped = try c.decode(Bool.self, forKey: .isFlipped)
        straighten = try c.decode(Double.self, forKey: .straighten)
        perspectiveVertical = try c.decode(Double.self, forKey: .perspectiveVertical)
        perspectiveHorizontal = try c.decode(Double.self, forKey: .perspectiveHorizontal)
        lensCurve = try c.decodeIfPresent(Double.self, forKey: .lensCurve) ?? 0
        crop = try c.decode(CGRect.self, forKey: .crop)
    }
}

/// Seconds from the start of the original video.
public struct ClipRange: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
}

public struct RawOptions: Codable, Hashable, Sendable {
    /// The decoder the edit was made with, so a later OS does not change its look.
    public var decoderVersion: String?
    /// `nil` uses the default of the file.
    public var lensCorrection: Bool?
    public init() {}
}

// MARK: - Storage

public enum RecipeError: Error, Equatable {
    case notARecipe
    case newerVersion(Int)
}

extension Recipe: Codable {
    private enum Key: String, CodingKey { case version, values, curves, mixer, grading, look, masks, retouch, geometry, raw, clip, background, portrait, sky, cleaning, motion, layers, layerSubject }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        let stored = try c.decodeIfPresent([String: Double].self, forKey: .values) ?? [:]
        for (key, value) in stored {
            if let known = Adjustment(rawValue: key) { self[known] = value } else { values[key] = value }
        }
        curves = try c.decodeIfPresent(Curves.self, forKey: .curves) ?? Curves()
        mixer = try c.decodeIfPresent(ColorMixer.self, forKey: .mixer) ?? ColorMixer()
        grading = try c.decodeIfPresent(Grading.self, forKey: .grading) ?? Grading()
        look = try c.decodeIfPresent(AppliedLook.self, forKey: .look)
        masks = try c.decodeIfPresent([Mask].self, forKey: .masks) ?? []
        retouch = try c.decodeIfPresent([RetouchSpot].self, forKey: .retouch) ?? []
        geometry = try c.decodeIfPresent(Geometry.self, forKey: .geometry) ?? Geometry()
        raw = try c.decodeIfPresent(RawOptions.self, forKey: .raw) ?? RawOptions()
        clip = try c.decodeIfPresent(ClipRange.self, forKey: .clip)
        background = try c.decodeIfPresent(Background.self, forKey: .background)
        portrait = try c.decodeIfPresent(Portrait.self, forKey: .portrait)
        sky = try c.decodeIfPresent(Sky.self, forKey: .sky)
        motion = try c.decodeIfPresent(Motion.self, forKey: .motion)
        layers = try c.decodeIfPresent([Layer].self, forKey: .layers) ?? []
        layerSubject = try c.decodeIfPresent(MaskShape.self, forKey: .layerSubject)
        cleaning = try c.decodeIfPresent(Double.self, forKey: .cleaning) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(Recipe.currentVersion, forKey: .version)
        try c.encode(values, forKey: .values)
        if !curves.isIdentity { try c.encode(curves, forKey: .curves) }
        if !mixer.isIdentity { try c.encode(mixer, forKey: .mixer) }
        if grading != Grading() { try c.encode(grading, forKey: .grading) }
        try c.encodeIfPresent(look, forKey: .look)
        if !masks.isEmpty { try c.encode(masks, forKey: .masks) }
        if !retouch.isEmpty { try c.encode(retouch, forKey: .retouch) }
        if !geometry.isIdentity { try c.encode(geometry, forKey: .geometry) }
        if raw != RawOptions() { try c.encode(raw, forKey: .raw) }
        try c.encodeIfPresent(clip, forKey: .clip)
        try c.encodeIfPresent(background, forKey: .background)
        try c.encodeIfPresent(portrait, forKey: .portrait)
        try c.encodeIfPresent(sky, forKey: .sky)
        try c.encodeIfPresent(motion, forKey: .motion)
        if !layers.isEmpty { try c.encode(layers, forKey: .layers) }
        try c.encodeIfPresent(layerSubject, forKey: .layerSubject)
        if cleaning != 0 { try c.encode(cleaning, forKey: .cleaning) }
    }
}

public enum RecipeCoder {
    /// Identifies Rawly's data inside Photos. Never change it, or old edits stop opening.
    public static let formatIdentifier = "app.rawly.recipe"

    /// One byte more and Photos raises an exception that ends the app. Measured on iOS 27.3, not documented by Apple.
    public static let photosLimit = 2_097_152

    typealias Migration = @Sendable (inout [String: Any]) throws -> Void
    /// `migrations[n]` upgrades stored JSON from version n to n + 1.
    static let migrations: [Int: Migration] = [
        // Version 2 adds curves, color mixer and color grading. Old edits simply have none.
        1: { _ in },
        // Version 3 adds masks.
        2: { _ in },
        // Version 4 adds retouching.
        3: { _ in },
        // Version 5 adds the kept part of a video.
        4: { _ in },
        // Version 6 adds the correction of curved lines and a replaced background.
        5: { _ in },
        // Version 7 adds portrait tools, another sky and AI noise reduction.
        6: { _ in },
        // Version 8 adds layers and the motion of videos.
        7: { _ in },
    ]

    public static func encode(_ recipe: Recipe) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(recipe)
    }

    public static func decode(_ data: Data) throws -> Recipe {
        let upgraded = try migrate(data, to: Recipe.currentVersion, using: migrations)
        return try JSONDecoder().decode(Recipe.self, from: upgraded)
    }

    static func migrate(_ data: Data, to target: Int, using migrations: [Int: Migration]) throws -> Data {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var version = json["version"] as? Int, version >= 1 else { throw RecipeError.notARecipe }
        guard version <= target else { throw RecipeError.newerVersion(version) }
        if version == target { return data }
        while version < target {
            guard let step = migrations[version] else { throw RecipeError.notARecipe }
            try step(&json)
            version += 1
            json["version"] = version
        }
        return try JSONSerialization.data(withJSONObject: json)
    }
}
