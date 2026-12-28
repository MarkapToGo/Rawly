import CoreGraphics

/// Moves the photo behind the crop. All values follow from the crop, so nothing new is stored.
extension Geometry {
    /// 5...100: how much of the photo the longer side of the crop covers.
    public var cropSize: Double {
        get { max(crop.width, crop.height) * 100 }
        set {
            // Both sides stay as long as the handles of the crop allow.
            let factor = max(min(max(newValue, 5), 100) / 100 / max(crop.width, crop.height, 0.001), min(0.05 / max(min(crop.width, crop.height), 0.001), 1))
            let width = crop.width * factor, height = crop.height * factor
            crop = Self.inside(CGRect(x: crop.midX - width / 2, y: crop.midY - height / 2, width: width, height: height))
        }
    }

    /// -100...100: 0 is the middle, the ends touch the border of the photo.
    public var cropShiftX: Double {
        get { Self.shift(crop.minX, crop.width) }
        set { crop.origin.x = Self.start(newValue, crop.width) }
    }
    public var cropShiftY: Double {
        get { Self.shift(crop.minY, crop.height) }
        set { crop.origin.y = Self.start(newValue, crop.height) }
    }
    public var canShiftX: Bool { 1 - crop.width > 0.002 }
    public var canShiftY: Bool { 1 - crop.height > 0.002 }

    /// Puts a point into the middle. Near the border the crop gets smaller, but not below 60 % of the photo, so doing it again changes nothing.
    public mutating func center(on point: CGPoint) {
        let wanted = min(2 * min(point.x, 1 - point.x) / max(crop.width, 0.001), 2 * min(point.y, 1 - point.y) / max(crop.height, 0.001))
        let least = max(0.6 / max(crop.width, crop.height, 0.001), 0.05 / max(min(crop.width, crop.height), 0.001))
        let factor = min(max(wanted, least), 1), width = crop.width * factor, height = crop.height * factor
        crop = Self.inside(CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height))
    }

    private static func inside(_ r: CGRect) -> CGRect {
        CGRect(x: min(max(r.minX, 0), 1 - r.width), y: min(max(r.minY, 0), 1 - r.height), width: r.width, height: r.height)
    }
    private static func shift(_ start: Double, _ length: Double) -> Double { 1 - length > 0.002 ? min(max(start / (1 - length) * 200 - 100, -100), 100) : 0 }
    private static func start(_ shift: Double, _ length: Double) -> Double { max(1 - length, 0) * (min(max(shift, -100), 100) + 100) / 200 }
}
