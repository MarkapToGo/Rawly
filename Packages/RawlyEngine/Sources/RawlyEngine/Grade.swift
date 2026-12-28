import CoreImage
import Foundation
import Synchronization
import simd

// MARK: - Curves

public struct CurvePoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Points in display brightness, 0...1. An empty list is a straight line.
public struct Curves: Codable, Hashable, Sendable {
    public enum Channel: String, CaseIterable, Sendable, Identifiable {
        case master, red, green, blue
        public var id: String { rawValue }
    }

    public var master: [CurvePoint] = []
    public var red: [CurvePoint] = []
    public var green: [CurvePoint] = []
    public var blue: [CurvePoint] = []
    public init() {}
    public var isIdentity: Bool { self == Curves() }

    /// The stored points, or the two ends of a straight line. Setting a straight line stores nothing.
    public subscript(_ channel: Channel) -> [CurvePoint] {
        get {
            let points = switch channel { case .master: master; case .red: red; case .green: green; case .blue: blue }
            return points.isEmpty ? [CurvePoint(0, 0), CurvePoint(1, 1)] : points
        }
        set {
            let sorted = newValue.map { CurvePoint(min(max($0.x, 0), 1), min(max($0.y, 0), 1)) }.sorted { $0.x < $1.x }
            let stored = sorted == [CurvePoint(0, 0), CurvePoint(1, 1)] ? [] : sorted
            switch channel { case .master: master = stored; case .red: red = stored; case .green: green = stored; case .blue: blue = stored }
        }
    }

    /// Smooth and free of overshoot (monotone cubic interpolation).
    public static func evaluate(_ p: [CurvePoint], at x: Double) -> Double {
        guard let first = p.first, let last = p.last else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let slopes = zip(p, p.dropFirst()).map { ($1.y - $0.y) / max($1.x - $0.x, 1e-6) }
        func tangent(_ i: Int) -> Double {
            if i == 0 { return slopes[0] }
            if i == p.count - 1 { return slopes[i - 1] }
            let a = slopes[i - 1], b = slopes[i]
            return a * b <= 0 ? 0 : 2 * a * b / (a + b)
        }
        let i = (p.lastIndex { $0.x <= x } ?? 0), h = max(p[i + 1].x - p[i].x, 1e-6), t = (x - p[i].x) / h
        let t2 = t * t, t3 = t2 * t
        return (2 * t3 - 3 * t2 + 1) * p[i].y + (t3 - 2 * t2 + t) * h * tangent(i) + (3 * t2 - 2 * t3) * p[i + 1].y + (t3 - t2) * h * tangent(i + 1)
    }

    func scaled(_ s: Double) -> Curves {
        var result = Curves()
        for channel in Channel.allCases { result[channel] = self[channel].map { CurvePoint($0.x, $0.x + ($0.y - $0.x) * s) } }
        return result
    }

    static let tableSize = 1024
    private static let tables = TableCache<Curves>()
    var table: CIImage { Self.tables.image(for: self) { makeTable() } }

    private func makeTable() -> CIImage {
        let points = [red, green, blue].enumerated().map { self[[Channel.red, .green, .blue][$0.offset]] }, all = self[.master]
        return Table.image(Self.tableSize) { i in
            let x = Double(i) / Double(Self.tableSize - 1)
            func value(_ c: Int) -> Float { Float(Self.evaluate(all, at: Self.evaluate(points[c], at: x))) }
            return SIMD4(value(0), value(1), value(2), 1)
        }
    }
}

// MARK: - Color mixer

public enum ColorRange: String, CaseIterable, Sendable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    public var id: String { rawValue }
    /// Center in degrees of the Oklab hue circle.
    public var hue: Double {
        switch self { case .red: 27; case .orange: 55; case .yellow: 100; case .green: 142; case .aqua: 195; case .blue: 255; case .purple: 300; case .magenta: 340 }
    }

    /// The range that matches a linear working-space color. `nil` for gray.
    public static func nearest(to rgb: SIMD3<Double>) -> ColorRange? {
        let lab = Oklab.from(rgb)
        guard hypot(lab.y, lab.z) > 0.015 else { return nil }
        let hue = atan2(lab.z, lab.y) * 180 / .pi
        return allCases.min { abs(remainder($0.hue - hue, 360)) < abs(remainder($1.hue - hue, 360)) }
    }
}

/// -100...100 each.
public struct MixerValue: Codable, Hashable, Sendable {
    public var hue = 0.0
    public var saturation = 0.0
    public var luminance = 0.0
    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) { self.hue = hue; self.saturation = saturation; self.luminance = luminance }
}

public struct ColorMixer: Hashable, Sendable {
    public private(set) var values: [String: MixerValue] = [:]
    public init() {}
    public var isIdentity: Bool { values.isEmpty }

    public subscript(_ range: ColorRange) -> MixerValue {
        get { values[range.rawValue] ?? MixerValue() }
        set { values[range.rawValue] = newValue == MixerValue() ? nil : newValue }
    }

    func scaled(_ s: Double) -> ColorMixer {
        var result = self
        result.values = values.mapValues { MixerValue(hue: $0.hue * s, saturation: $0.saturation * s, luminance: $0.luminance * s) }
        return result
    }

    /// Smooth blend between neighboring ranges for every degree.
    func value(atHue hue: Double) -> SIMD3<Double> {
        let ranges = ColorRange.allCases, h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let next = ranges.firstIndex { $0.hue > h } ?? 0, previous = (next + ranges.count - 1) % ranges.count
        let span = (ranges[next].hue - ranges[previous].hue + 360).truncatingRemainder(dividingBy: 360)
        let position = (h - ranges[previous].hue + 360).truncatingRemainder(dividingBy: 360) / span
        let t = position * position * (3 - 2 * position)
        func vector(_ r: ColorRange) -> SIMD3<Double> { let v = self[r]; return SIMD3(v.hue, v.saturation, v.luminance) / 100 }
        return vector(ranges[previous]) * (1 - t) + vector(ranges[next]) * t
    }

    static let tableSize = 720
    private static let tables = TableCache<ColorMixer>()
    var table: CIImage { Self.tables.image(for: self) { makeTable() } }

    private func makeTable() -> CIImage {
        Table.image(Self.tableSize) { let v = value(atHue: Double($0) / 2); return SIMD4(Float(v.x), Float(v.y), Float(v.z), 1) }
    }
}

extension ColorMixer: Codable {
    public init(from decoder: any Decoder) throws { values = try decoder.singleValueContainer().decode([String: MixerValue].self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(values) }
}

// MARK: - Color grading

public struct GradingWheel: Codable, Hashable, Sendable {
    /// Degrees, 0..<360, on the Oklab hue circle.
    public var hue = 0.0
    /// 0...100
    public var amount = 0.0
    /// -100...100
    public var luminance = 0.0
    public init(hue: Double = 0, amount: Double = 0, luminance: Double = 0) { self.hue = hue; self.amount = amount; self.luminance = luminance }

    var vector: CIVector {
        let r = hue * .pi / 180, a = amount / 100 * 0.1
        return CIVector(x: cos(r) * a, y: sin(r) * a, z: luminance / 100)
    }
}

public struct Grading: Codable, Hashable, Sendable {
    public enum Zone: String, CaseIterable, Sendable, Identifiable {
        case shadows, midtones, highlights, global
        public var id: String { rawValue }
        public var path: WritableKeyPath<Grading, GradingWheel> & Sendable {
            switch self { case .shadows: \.shadows; case .midtones: \.midtones; case .highlights: \.highlights; case .global: \.global }
        }
    }

    public var shadows = GradingWheel()
    public var midtones = GradingWheel()
    public var highlights = GradingWheel()
    public var global = GradingWheel()
    /// 0...100, how far the zones overlap.
    public var blending = 50.0
    /// -100...100, positive gives more room to the highlights.
    public var balance = 0.0
    public init() {}
    public var isIdentity: Bool { Zone.allCases.allSatisfy { self[keyPath: $0.path].amount == 0 && self[keyPath: $0.path].luminance == 0 } }

    func scaled(_ s: Double) -> Grading {
        var result = self
        for zone in Zone.allCases { result[keyPath: zone.path].amount *= s; result[keyPath: zone.path].luminance *= s }
        return result
    }
}

// MARK: - Helpers

enum Oklab {
    static func from(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
        let l = Kernels.toLMS * rgb, c = SIMD3(cbrt(l.x), cbrt(l.y), cbrt(l.z))
        return SIMD3(0.2104542553 * c.x + 0.7936177850 * c.y - 0.0040720468 * c.z,
                     1.9779984951 * c.x - 2.4285922050 * c.y + 0.4505937099 * c.z,
                     0.0259040371 * c.x + 0.7827717662 * c.y - 0.8086757660 * c.z)
    }
}

/// Keeps the last tables, because they stay the same while another slider moves.
final class TableCache<Key: Hashable & Sendable>: Sendable {
    private let stored = Mutex<[(key: Key, image: CIImage)]>([])

    func image(for key: Key, make: () -> CIImage) -> CIImage {
        if let hit = stored.withLock({ $0.first { $0.key == key }?.image }) { return hit }
        let image = make()
        stored.withLock { if $0.count >= 8 { $0.removeFirst() }; $0.append((key, image)) }
        return image
    }
}

/// Small lookup tables as images without a color space, so Core Image never converts them.
enum Table {
    static func image(_ count: Int, _ value: (Int) -> SIMD4<Float>) -> CIImage {
        let data = (0..<count).map(value).withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: count * 16, size: CGSize(width: count, height: 1), format: .RGBAf, colorSpace: nil)
    }
}
