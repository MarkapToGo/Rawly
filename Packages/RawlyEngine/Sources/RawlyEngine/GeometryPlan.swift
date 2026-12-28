import CoreGraphics
import CoreImage
import simd

/// Turns `Geometry` into pixels. The photo always covers the whole frame, so no empty corners can appear.
/// Core Image coordinates: origin at the bottom left.
public struct GeometryPlan: Sendable {
    /// Size after quarter turns, before the crop.
    public let frame: CGSize
    /// Crop rectangle in the frame, in whole pixels.
    public let crop: CGRect
    /// Source pixel to frame pixel.
    let matrix: simd_double3x3
    let isProjective: Bool
    /// Bend of the lens around the middle of the photo.
    private let lens: Lens

    public init(_ g: Geometry, source: CGSize) {
        let w = source.width, h = source.height
        lens = Lens(g.lensCurve, source: source)
        let turned = g.quarterTurns % 2 == 0 ? source : CGSize(width: h, height: w)
        frame = turned

        // Centered and scaled so the long edge spans -1...1.
        let unit = max(w, h) / 2
        var m = Self.scale(1 / unit) * Self.translate(-w / 2, -h / 2)
        if g.isFlipped { m = simd_double3x3(diagonal: [-1, 1, 1]) * m }
        m = Self.rotate(-Double(((g.quarterTurns % 4) + 4) % 4) * .pi / 2) * m
        isProjective = g.perspectiveVertical != 0 || g.perspectiveHorizontal != 0
        if isProjective {
            var p = matrix_identity_double3x3
            p[0][2] = g.perspectiveHorizontal / 100 * 0.35
            p[1][2] = g.perspectiveVertical / 100 * 0.35
            m = p * m
        }
        m = Self.rotate(-g.straighten * .pi / 180) * m

        let half = SIMD2(turned.width / 2 / unit, turned.height / 2 / unit)
        if g.straighten != 0 || isProjective {
            // Smallest zoom at which every frame corner still lies on the photo.
            let back = m.inverse
            func covers(_ zoom: Double) -> Bool {
                [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].allSatisfy { sx, sy in
                    let q = back * SIMD3(sx * half.x / zoom, sy * half.y / zoom, 1)
                    guard q.z > 0 else { return false }
                    let x = q.x / q.z, y = q.y / q.z
                    return x >= -1e-6 && y >= -1e-6 && x <= w + 1e-6 && y <= h + 1e-6
                }
            }
            var low = 1.0, high = 1.0
            while !covers(high), high < 64 { high *= 1.5 }
            for _ in 0..<40 {
                let middle = (low + high) / 2
                if covers(middle) { high = middle } else { low = middle }
            }
            m = Self.scale(high) * m
        }
        matrix = Self.translate(turned.width / 2, turned.height / 2) * Self.scale(unit) * m

        let c = g.crop.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        let unitCrop = c.isNull || c.width <= 0 || c.height <= 0 ? CGRect(x: 0, y: 0, width: 1, height: 1) : c
        let x0 = (unitCrop.minX * turned.width).rounded(), x1 = (unitCrop.maxX * turned.width).rounded()
        let y0 = ((1 - unitCrop.maxY) * turned.height).rounded(), y1 = ((1 - unitCrop.minY) * turned.height).rounded()
        crop = CGRect(x: x0, y: y0, width: max(x1 - x0, 1), height: max(y1 - y0, 1))
    }

    public func apply(to photo: CIImage, cropped: Bool = true) -> CIImage {
        let image = lens.apply(to: photo)
        let e = image.extent
        let clamped = image.clampedToExtent()
        let moved: CIImage
        if isProjective {
            // The filter maps the corners of the photo to the given points.
            let filter = CIFilter(name: "CIPerspectiveTransform")!
            filter.setValue(image, forKey: kCIInputImageKey)
            for (key, corner) in [("inputTopLeft", CGPoint(x: e.minX, y: e.maxY)), ("inputTopRight", CGPoint(x: e.maxX, y: e.maxY)),
                                  ("inputBottomLeft", e.origin), ("inputBottomRight", CGPoint(x: e.maxX, y: e.minY))] {
                filter.setValue(CIVector(cgPoint: Self.project(matrix, corner)), forKey: key)
            }
            moved = filter.outputImage!
        } else {
            let m = matrix
            moved = clamped.transformed(by: CGAffineTransform(a: m[0][0], b: m[0][1], c: m[1][0], d: m[1][1], tx: m[2][0], ty: m[2][1]))
        }
        let rect = cropped ? crop : CGRect(origin: .zero, size: frame)
        return moved.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    /// Source pixel to frame pixel.
    public func map(_ p: CGPoint) -> CGPoint { Self.project(matrix, lens.straight(p)) }

    /// Point in the cropped result back to the source photo.
    public func sourcePoint(forResult p: CGPoint) -> CGPoint {
        lens.source(Self.project(matrix.inverse, CGPoint(x: p.x + crop.minX, y: p.y + crop.minY)))
    }

    /// Point in the source photo to the cropped result.
    public func resultPoint(forSource p: CGPoint) -> CGPoint {
        let q = map(p)
        return CGPoint(x: q.x - crop.minX, y: q.y - crop.minY)
    }

    private static func project(_ m: simd_double3x3, _ p: CGPoint) -> CGPoint {
        let q = m * SIMD3(p.x, p.y, 1)
        return CGPoint(x: q.x / q.z, y: q.y / q.z)
    }
    private static func scale(_ s: Double) -> simd_double3x3 { simd_double3x3(diagonal: [s, s, 1]) }
    private static func translate(_ x: Double, _ y: Double) -> simd_double3x3 {
        simd_double3x3(columns: ([1, 0, 0], [0, 1, 0], [x, y, 1]))
    }
    /// Counterclockwise.
    private static func rotate(_ a: Double) -> simd_double3x3 {
        simd_double3x3(columns: ([cos(a), sin(a), 0], [-sin(a), cos(a), 0], [0, 0, 1]))
    }
}

/// Every point moves along its line to the middle: `source = middle + d * (1 + k * d²) / size`, with d = 1 in the corners.
/// The factor is never above 1, so no empty areas can appear.
struct Lens: Sendable {
    let middle: CGPoint, radius: Double, k: Double, size: Double

    init(_ value: Double, source: CGSize) {
        middle = CGPoint(x: source.width / 2, y: source.height / 2)
        radius = max(hypot(source.width, source.height) / 2, 1)
        k = -min(max(value, -100), 100) / 100 * 0.25
        size = max(1 + k, 1)
    }

    /// A point with straight lines to the same point in the photo.
    func source(_ p: CGPoint) -> CGPoint {
        guard k != 0 else { return p }
        let x = (p.x - middle.x) / radius, y = (p.y - middle.y) / radius, f = (1 + k * (x * x + y * y)) / size
        return CGPoint(x: middle.x + x * f * radius, y: middle.y + y * f * radius)
    }

    /// The other way round. There is no short formula, but a few steps are exact.
    func straight(_ p: CGPoint) -> CGPoint {
        guard k != 0 else { return p }
        let x = (p.x - middle.x) / radius, y = (p.y - middle.y) / radius, wanted = hypot(x, y) * size
        guard wanted > 0 else { return p }
        var d = wanted
        for _ in 0..<12 { d -= (d + k * d * d * d - wanted) / max(1 + 3 * k * d * d, 0.05) }
        let f = d * size / wanted
        return CGPoint(x: middle.x + x * f * radius, y: middle.y + y * f * radius)
    }

    func apply(to image: CIImage) -> CIImage {
        guard k != 0, let kernel = Kernels.all["lens"] else { return image }
        let e = image.extent, center = CGPoint(x: e.midX, y: e.midY), least = min((1 + k) / size, 1 / size)
        let result = kernel.apply(extent: e, roiCallback: { _, r in
            let inner = CGRect(x: center.x + (r.minX - center.x) * least, y: center.y + (r.minY - center.y) * least, width: r.width * least, height: r.height * least)
            return r.union(inner).insetBy(dx: -2, dy: -2)
        }, arguments: [image.clampedToExtent(), CIVector(x: center.x, y: center.y, z: radius, w: k), size])
        return result ?? image
    }
}
