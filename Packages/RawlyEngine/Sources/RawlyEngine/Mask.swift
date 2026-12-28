import CoreGraphics
import Foundation

/// Local adjustments. All positions are parts of the photo before the crop, 0...1, origin at the bottom left,
/// so a mask stays in place when the crop changes. Lengths are parts of the longer edge.
public struct Mask: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Empty shows a name made from the shape.
    public var name = ""
    public var isEnabled = true
    public var isInverted = false
    public var parts: [MaskPart]
    /// Keyed by `Adjustment.rawValue`.
    public private(set) var values: [String: Double] = [:]

    public init(id: String = UUID().uuidString, parts: [MaskPart]) { self.id = id; self.parts = parts }

    /// The sliders that work inside a mask.
    public static let adjustments: [Adjustment] = [Adjustment.Group.light, .color, .detail].flatMap(\.adjustments)

    public subscript(_ adjustment: Adjustment) -> Double {
        get { values[adjustment.rawValue] ?? 0 }
        set {
            guard Self.adjustments.contains(adjustment) else { return }
            var recipe = Recipe()
            recipe[adjustment] = newValue
            values[adjustment.rawValue] = recipe.values[adjustment.rawValue]
        }
    }

    public mutating func resetAdjustments() { values = [:] }

    /// Does it change anything?
    var isActive: Bool { isEnabled && !parts.isEmpty && !recipe.values.isEmpty }

    var recipe: Recipe {
        var recipe = Recipe()
        for adjustment in Self.adjustments { recipe[adjustment] = self[adjustment] }
        return recipe
    }
}

public struct MaskPart: Codable, Hashable, Identifiable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case add, subtract, intersect }

    public var id: String
    public var mode = Mode.add
    public var isInverted = false
    /// 0...100, how soft the edge is. The brush and the linear gradient have their own.
    public var feather: Double
    public var shape: MaskShape

    public init(id: String = UUID().uuidString, mode: Mode = .add, isInverted: Bool = false, shape: MaskShape) {
        self.id = id; self.mode = mode; self.isInverted = isInverted; self.shape = shape
        feather = switch shape { case .radial: 50; case .luminance, .color: 40; default: 0 }
    }
}

public enum MaskShape: Codable, Hashable, Sendable {
    public enum Area: String, Codable, Sendable { case subject, person, object, sky }

    /// Full at `from`, nothing at `to`.
    case linear(from: CGPoint, to: CGPoint)
    /// Half axes and angle in degrees, counterclockwise.
    case radial(center: CGPoint, width: Double, height: Double, angle: Double)
    case brush(strokes: [BrushStroke])
    /// Brightness as shown, 0...1.
    case luminance(low: Double, high: Double)
    /// A color of the photo in Oklab. Tolerance 0...100.
    case color(l: Double, a: Double, b: Double, tolerance: Double)
    /// Found by the system. The result is stored as a small gray PNG, so it looks the same everywhere.
    case area(kind: Area, point: CGPoint?, image: Data)

    /// A range around a linear Display P3 color.
    public static func color(like rgb: SIMD3<Double>) -> MaskShape {
        let lab = Oklab.from(rgb)
        return .color(l: lab.x, a: lab.y, b: lab.z, tolerance: 30)
    }
}

public struct BrushStroke: Codable, Hashable, Sendable {
    /// x, y and pressure, one after the other. Flat and rounded, because strokes have many points.
    public private(set) var points: [Double] = []
    /// Radius at full pressure.
    public let radius: Double
    /// 0...1
    public let hardness: Double
    public let strength: Double
    public let isErasing: Bool

    public init(radius: Double, hardness: Double, strength: Double = 1, isErasing: Bool = false) {
        self.radius = radius; self.hardness = hardness; self.strength = strength; self.isErasing = isErasing
    }

    public mutating func add(_ point: CGPoint, pressure: Double = 1) {
        func round(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        points += [round(point.x), round(point.y), (min(max(pressure, 0), 1) * 100).rounded() / 100]
    }

    var count: Int { points.count / 3 }

    /// The same stroke with more points at the end?
    func continues(_ other: BrushStroke) -> Bool {
        radius == other.radius && hardness == other.hardness && strength == other.strength && isErasing == other.isErasing
            && points.count >= other.points.count && points.starts(with: other.points)
    }
}
