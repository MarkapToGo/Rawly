import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Synchronization

/// Turns masks into gray images with the size of the photo.
public enum MaskRenderer {
    private struct Stored { let photo: UUID; let parts: [MaskPart]; let isInverted: Bool; let image: CIImage }
    private static let mattes = Mutex<[Stored]>([])

    static func clearCaches() { mattes.withLock { $0 = [] } }

    /// The matte as a picture in memory. It stays the same while a slider moves.
    static func stored(_ mask: Mask, _ base: BaseImage) -> CIImage {
        // Full-size mattes are needed only once, for the export.
        let isSmall = base.image.extent.width * base.image.extent.height < 9_000_000
        if isSmall, let known = mattes.withLock({ $0.first { $0.photo == base.id && $0.isInverted == mask.isInverted && $0.parts == mask.parts }?.image }) { return known }
        let image = matte(mask, base)
        guard let result = RenderEngine.shared.stored(image, format: kCVPixelFormatType_OneComponent8) else { return image }
        if isSmall {
            mattes.withLock {
                if $0.count >= 12 { $0.removeFirst() }
                $0.append(Stored(photo: base.id, parts: mask.parts, isInverted: mask.isInverted, image: result))
            }
        }
        return result
    }

    public static func matte(_ mask: Mask, _ base: BaseImage) -> CIImage {
        let extent = base.image.extent
        var result = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: extent)
        for (i, part) in mask.parts.enumerated() {
            let shape = image(part, base)
            // The first part always starts the mask.
            let mode: Double = switch i == 0 ? .add : part.mode { case .add: 0; case .subtract: 1; case .intersect: 2 }
            result = Kernels.color("maskCombine", extent, [result, shape, mode, part.isInverted ? 1.0 : 0.0])
        }
        return mask.isInverted ? Kernels.color("maskInvert", extent, [result]) : result
    }

    private static func image(_ part: MaskPart, _ base: BaseImage) -> CIImage {
        let extent = base.image.extent, long = max(extent.width, extent.height), feather = part.feather / 100
        func place(_ p: CGPoint) -> CIVector { CIVector(x: p.x * extent.width, y: p.y * extent.height) }
        switch part.shape {
        case .linear(let from, let to):
            return Kernels.color("maskLinear", extent, [place(from), place(to)])
        case .radial(let center, let width, let height, let angle):
            return Kernels.color("maskRadial", extent, [place(center), CIVector(x: width * long, y: height * long), angle * .pi / 180, feather])
        case .luminance(let low, let high):
            // Uses the photo before all edits, so moving a slider does not change the mask.
            return Kernels.color("maskLuminance", extent, [base.image, CIVector(x: low, y: high, z: feather * 0.35)])
        case .color(let l, let a, let b, let tolerance):
            return Kernels.color("maskColor", extent, [base.image, CIVector(x: l, y: a, z: b), CIVector(x: 0.005 + tolerance / 100 * 0.2, y: feather * 0.15)])
        case .brush(let strokes):
            return fit(BrushRaster.shared.image(strokes, aspect: base.fullSize), extent, blur: 0)
        case .area(_, _, let data):
            return fit(areas.image(for: data) { decode(data) }, extent, blur: feather * 0.03 * long)
        }
    }

    private static func fit(_ image: CIImage, _ extent: CGRect, blur: CGFloat) -> CIImage {
        let scaled = image.clampedToExtent().transformed(by: .init(scaleX: extent.width / image.extent.width, y: extent.height / image.extent.height))
        return (blur > 0 ? scaled.applyingGaussianBlur(sigma: blur) : scaled).cropped(to: extent)
    }

    private static let areas = TableCache<Data>()

    private static func decode(_ data: Data) -> CIImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        // Plain numbers, not a picture: no color conversion.
        return CIImage(cgImage: image, options: [.colorSpace: NSNull()])
    }

    /// `nil` when the data is damaged.
    static func picture(_ data: Data) -> CIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return CIImage(cgImage: image, options: [.colorSpace: NSNull()])
    }

    /// Gray values, first row at the top.
    static func encode(_ pixels: [UInt8], width: Int, height: Int) -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Paints strokes into a bitmap. While painting, only the new points are drawn.
final class BrushRaster: Sendable {
    static let shared = BrushRaster()
    static let longEdge = 1536.0

    private struct Entry { var strokes: [BrushStroke]; let width: Int; let height: Int; var pixels: [UInt8]; var image: CIImage? }
    private let entries = Mutex<[Entry]>([])

    func image(_ strokes: [BrushStroke], aspect: CGSize) -> CIImage {
        let factor = Self.longEdge / max(aspect.width, aspect.height, 1)
        let width = max(Int(aspect.width * factor), 1), height = max(Int(aspect.height * factor), 1)
        return entries.withLock { entries in
            let index = entries.lastIndex { $0.width == width && $0.height == height && Self.extends($0.strokes, strokes) }
            var entry = index.map { entries.remove(at: $0) } ?? Entry(strokes: [], width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height))
            if entry.strokes != strokes || entry.image == nil {
                Self.draw(strokes, after: entry.strokes, &entry.pixels, width, height)
                entry.strokes = strokes
                entry.image = CIImage(bitmapData: Data(entry.pixels), bytesPerRow: width, size: CGSize(width: width, height: height), format: .R8, colorSpace: nil)
            }
            if entries.count >= 6 { entries.removeFirst() }
            entries.append(entry)
            return entry.image!
        }
    }

    private static func extends(_ old: [BrushStroke], _ new: [BrushStroke]) -> Bool {
        guard old.count <= new.count else { return false }
        guard let last = old.indices.last else { return true }
        return old[..<last] == new[..<last] && new[last].continues(old[last]) && (old.count == new.count || new[last] == old[last])
    }

    private static func draw(_ strokes: [BrushStroke], after old: [BrushStroke], _ pixels: inout [UInt8], _ width: Int, _ height: Int) {
        let long = Double(max(width, height))
        pixels.withUnsafeMutableBufferPointer { buffer in
            for (i, stroke) in strokes.enumerated() where i >= old.count - 1 {
                let known = i < old.count ? old[i].count : 0
                guard stroke.count > known else { continue }
                func point(_ k: Int) -> (x: Double, y: Double, r: Double) {
                    let p = stroke.points[(k * 3)..<(k * 3 + 3)], b = p.startIndex
                    // Light pressure paints thinner, but never invisible.
                    return (p[b] * Double(width), (1 - p[b + 1]) * Double(height), max(stroke.radius * long * (0.25 + 0.75 * p[b + 2]), 0.75))
                }
                for k in known..<stroke.count {
                    segment(point(max(k - 1, 0)), point(k), stroke, buffer, width, height)
                }
            }
        }
    }

    /// One stroke in a part of the photo, sharp also for tiny spots. `region` is in 0...1, origin at the bottom left.
    static func image(_ stroke: BrushStroke, region: CGRect, width: Int, height: Int, photo: CGSize) -> CIImage {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let scale = Double(width) / (region.width * photo.width), long = max(photo.width, photo.height)
        pixels.withUnsafeMutableBufferPointer { buffer in
            func point(_ k: Int) -> (x: Double, y: Double, r: Double) {
                ((stroke.points[k * 3] - region.minX) * photo.width * scale, (region.maxY - stroke.points[k * 3 + 1]) * photo.height * scale, max(stroke.radius * long * (0.25 + 0.75 * stroke.points[k * 3 + 2]) * scale, 0.75))
            }
            for k in 0..<stroke.count { segment(point(max(k - 1, 0)), point(k), stroke, buffer, width, height) }
        }
        return CIImage(bitmapData: Data(pixels), bytesPerRow: width, size: CGSize(width: width, height: height), format: .R8, colorSpace: nil)
    }

    private static func segment(_ a: (x: Double, y: Double, r: Double), _ b: (x: Double, y: Double, r: Double), _ stroke: BrushStroke,
                                _ buffer: UnsafeMutableBufferPointer<UInt8>, _ width: Int, _ height: Int) {
        let reach = max(a.r, b.r) + 1
        let x0 = max(Int(min(a.x, b.x) - reach), 0), x1 = min(Int(max(a.x, b.x) + reach), width - 1)
        let y0 = max(Int(min(a.y, b.y) - reach), 0), y1 = min(Int(max(a.y, b.y) + reach), height - 1)
        guard x0 <= x1, y0 <= y1 else { return }
        let dx = b.x - a.x, dy = b.y - a.y, length = max(dx * dx + dy * dy, 1e-9), hard = min(stroke.hardness, 0.98)
        for y in y0...y1 {
            let py = Double(y) + 0.5 - a.y
            for x in x0...x1 {
                let px = Double(x) + 0.5 - a.x
                let t = min(max((px * dx + py * dy) / length, 0), 1)
                let ex = px - t * dx, ey = py - t * dy, r = a.r + (b.r - a.r) * t
                let d = (ex * ex + ey * ey).squareRoot() / r
                if d >= 1 { continue }
                let s = d <= hard ? 0 : (d - hard) / (1 - hard)
                let value = UInt8((1 - s * s * (3 - 2 * s)) * stroke.strength * 255)
                let i = y * width + x
                buffer[i] = stroke.isErasing ? min(buffer[i], 255 - value) : max(buffer[i], value)
            }
        }
    }
}
