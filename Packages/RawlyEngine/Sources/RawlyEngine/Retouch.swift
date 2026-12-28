import CoreImage
import Foundation
import Synchronization

/// Covers a spot with another part of the same photo.
public struct RetouchSpot: Codable, Hashable, Identifiable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Takes the texture of the source and the color and light of the surroundings.
        case heal
        /// Copies the source as it is.
        case clone
        /// A model painted new background. It is stored in `fill`.
        case remove
    }

    public var id: String
    public var mode: Mode
    public var stroke: BrushStroke
    /// From the spot to its source, as parts of the photo before the crop.
    public var offset: CGPoint
    /// 0...100
    public var opacity = 100.0
    public var fill: Fill?

    public init(id: String = UUID().uuidString, mode: Mode, stroke: BrushStroke, offset: CGPoint) {
        self.id = id; self.mode = mode; self.stroke = stroke; self.offset = offset
    }

    /// Middle of the painted area.
    public var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    /// Around the points, without the radius.
    var bounds: CGRect {
        if let fill { return fill.region }
        var x = (1.0, 0.0), y = (1.0, 0.0)
        for i in stride(from: 0, to: stroke.points.count, by: 3) {
            x = (min(x.0, stroke.points[i]), max(x.1, stroke.points[i])); y = (min(y.0, stroke.points[i + 1]), max(y.1, stroke.points[i + 1]))
        }
        return stroke.points.isEmpty ? .zero : CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }

    /// With the radius and `margin` radiuses around it, in pixels of a photo of this size.
    func area(in size: CGSize, margin: Double) -> CGRect {
        let b = bounds, r = max(stroke.radius * max(size.width, size.height) * (1 + margin), 2 + margin * 4)
        return CGRect(x: b.minX * size.width - r, y: b.minY * size.height - r, width: b.width * size.width + 2 * r, height: b.height * size.height + 2 * r)
            .intersection(CGRect(origin: .zero, size: size)).integral
    }
}

/// Runs on the decoded photo, before all other steps. Only the painted areas are computed, and only once.
public enum Retoucher {
    private struct Entry { let photo: UUID; let isLarge: Bool; let spots: [RetouchSpot]; let result: BaseImage }
    private static let cache = Mutex<[Entry]>([])

    static func clearCaches() { cache.withLock { $0 = [] } }
    /// A full-size photo takes about 400 MB, so an export lets go of it at once.
    public static func forget(_ base: BaseImage) { cache.withLock { $0.removeAll { $0.photo == base.id } } }

    public static func apply(_ spots: [RetouchSpot], to base: BaseImage) -> BaseImage {
        guard !spots.isEmpty else { return base }
        // The longest known beginning saves the work for all earlier spots.
        let known = cache.withLock { entries in entries.filter { $0.photo == base.id && $0.spots.count <= spots.count && spots.starts(with: $0.spots) }.max { $0.spots.count < $1.spots.count } }
        if let known, known.spots.count == spots.count { return known.result }
        var image = known?.result.image ?? base.image
        for spot in spots[(known?.spots.count ?? 0)...] {
            if let patch = patch(spot, in: image) { image = patch.composited(over: image) }
        }
        // A reduced photo is stored as one picture, a full one keeps its small patches.
        let isLarge = base.image.extent.width * base.image.extent.height >= 9_000_000
        if !isLarge { image = RenderEngine.shared.stored(image) ?? image }
        var result = BaseImage(image: image, scale: base.scale, fullSize: base.fullSize, headroom: base.headroom)
        result.depth = base.depth
        result.clean = base.clean
        cache.withLock {
            if isLarge { $0.removeAll(where: \.isLarge) } else if $0.count >= 6 { $0.removeFirst() }
            $0.append(Entry(photo: base.id, isLarge: isLarge, spots: spots, result: result))
        }
        return result
    }

    private static func patch(_ spot: RetouchSpot, in image: CIImage) -> CIImage? {
        if spot.mode == .remove { return spot.fill.flatMap { cover($0, opacity: spot.opacity, in: image) } }
        let photo = image.extent.size, rect = spot.area(in: photo, margin: spot.mode == .heal ? 1 : 0.1)
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        let fit = min(1024 / max(rect.width, rect.height), 1), width = max(Int(rect.width * fit), 1), height = max(Int(rect.height * fit), 1)
        let region = CGRect(x: rect.minX / photo.width, y: rect.minY / photo.height, width: rect.width / photo.width, height: rect.height / photo.height)
        let matte = BrushRaster.image(spot.stroke, region: region, width: width, height: height, photo: photo).clampedToExtent()
            .transformed(by: .init(scaleX: rect.width / CGFloat(width), y: rect.height / CGFloat(height))).transformed(by: .init(translationX: rect.minX, y: rect.minY)).cropped(to: rect)
        // Whole pixels keep the grain of the source as sharp as the rest.
        let source = image.clampedToExtent().transformed(by: .init(translationX: -(spot.offset.x * photo.width).rounded(), y: -(spot.offset.y * photo.height).rounded())).cropped(to: rect)
        let target = image.cropped(to: rect)
        var change = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: rect)
        if spot.mode == .heal { change = smoothChange(target, source, matte, rect) }
        let result = Kernels.color("healBlend", rect, [target, source, change, matte, CIVector(x: spot.mode == .heal ? 1 : 0, y: spot.opacity / 100)])
        return placed(result, rect)
    }

    private static func placed(_ result: CIImage, _ rect: CGRect) -> CIImage? {
        // `stored` starts at zero.
        guard let stored = RenderEngine.shared.stored(result.transformed(by: .init(translationX: -rect.minX, y: -rect.minY))) else { return nil }
        return stored.transformed(by: .init(translationX: rect.minX, y: rect.minY))
    }

    /// Puts the painted background into the photo, with the light and the grain of its surroundings.
    private static func cover(_ fill: Fill, opacity: Double, in image: CIImage) -> CIImage? {
        let photo = image.extent.size
        let rect = CGRect(x: (fill.region.minX * photo.width).rounded(), y: (fill.region.minY * photo.height).rounded(), width: (fill.region.width * photo.width).rounded(), height: (fill.region.height * photo.height).rounded())
            .intersection(image.extent)
        guard rect.width >= 2, rect.height >= 2, let picture = CIImage(data: fill.picture), let mask = MaskRenderer.picture(fill.mask) else { return nil }
        func fitted(_ image: CIImage) -> CIImage {
            let x = rect.width / image.extent.width, y = rect.height / image.extent.height
            return image.clampedToExtent().transformed(by: .init(scaleX: x, y: y), highQualityDownsample: min(x, y) < 1).transformed(by: .init(translationX: rect.minX, y: rect.minY)).cropped(to: rect)
        }
        let target = image.cropped(to: rect), source = fitted(picture), matte = fitted(mask)
        // The model paints without grain, and in a large photo it paints softer than the camera.
        let radius = max(0.8, 0.6 * rect.width / picture.extent.width)
        func grain(_ image: CIImage) -> CIImage { Kernels.color("grainAmount", rect, [image, image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: rect), matte]) }
        func average(_ image: CIImage) -> SIMD4<Float> { RenderEngine.shared.pixel(image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)]), at: CGPoint(x: 0.5, y: 0.5)) }
        let outside = average(grain(target)), inside = average(grain(source))
        func level(_ sum: Float, _ weight: Float) -> Double { weight > 1e-5 ? pow(Double(sum / weight), 2) : 0 }
        let around = level(outside.x, outside.y), own = level(inside.z, inside.w)
        // From the average of the roots to the strength of even noise. No camera has more than the limit: beyond it are leaves or gravel,
        // and noise as strong as those shows as a pattern of dots.
        let strength = min(max(around * around - own * own, 0).squareRoot() * 1.48, 0.045)
        let grained = Kernels.color("grainFill", rect, [source, strength, max(1, rect.width / picture.extent.width * 0.5)])
        return placed(Kernels.color("healBlend", rect, [target, grained, smoothChange(target, source, matte, rect), matte, CIVector(x: 1, y: opacity / 100)]), rect)
    }

    private static func smoothChange(_ target: CIImage, _ source: CIImage, _ matte: CIImage, _ rect: CGRect) -> CIImage {
        // The change is smooth, so a small picture is enough and looks the same in preview and export.
        let small = min(192 / max(rect.width, rect.height), 1), size = CGRect(x: 0, y: 0, width: (rect.width * small).rounded(.up), height: (rect.height * small).rounded(.up))
        let difference = Kernels.color("healDifference", rect, [target, source, matte]).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
            .transformed(by: .init(scaleX: small, y: small), highQualityDownsample: small < 1).cropped(to: size)
        var fill = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: size)
        let long = max(size.width, size.height)
        for (i, sigma) in [0.4, 0.16, 0.07, 0.03, 0.012].enumerated() {
            let blurred = difference.applyingGaussianBlur(sigma: sigma * long).cropped(to: size)
            fill = Kernels.color("healFill", size, [fill, blurred, i == 0 ? 1.0 : 0.0])
        }
        return fill.clampedToExtent().transformed(by: .init(scaleX: 1 / small, y: 1 / small)).transformed(by: .init(translationX: rect.minX, y: rect.minY)).cropped(to: rect)
    }

    /// Looks for the place whose surroundings fit best. Returns `nil` when the spot covers nearly everything.
    public static func findSource(for stroke: BrushStroke, mode: RetouchSpot.Mode, in base: BaseImage, engine: RenderEngine) -> CGPoint? {
        let photo = base.image.extent.size, spot = RetouchSpot(mode: mode, stroke: stroke, offset: .zero)
        let near = spot.area(in: photo, margin: 0.5), reach = max(near.width, near.height) * 2.5
        let area = near.insetBy(dx: -reach, dy: -reach).intersection(base.image.extent).integral
        guard near.width >= 1, area.width >= 4, area.height >= 4 else { return nil }
        let scale = min(200 / max(area.width, area.height), 1), w = max(Int(area.width * scale), 4), h = max(Int(area.height * scale), 4)
        let small = base.image.clampedToExtent().transformed(by: .init(translationX: -area.minX, y: -area.minY)).transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: scale < 1)
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        pixels.withUnsafeMutableBytes { engine.context.render(small, toBitmap: $0.baseAddress!, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: Pipeline.workingSpace) }
        // Roughly how the eye sees differences.
        let seen = pixels.map { p in SIMD3(p.x, p.y, p.z).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 4)).squareRoot() }

        let long = max(photo.width, photo.height) * scale, r = max(stroke.radius * long, 1)
        let points = stride(from: 0, to: stroke.points.count, by: 3).map { i in
            SIMD2((stroke.points[i] * photo.width - area.minX) * scale, Double(h) - (stroke.points[i + 1] * photo.height - area.minY) * scale)
        }
        var inside = [Bool](repeating: false, count: w * h), ring: [SIMD2<Int>] = [], covered: [SIMD2<Int>] = []
        for y in 0..<h { for x in 0..<w {
            let p = SIMD2(Double(x) + 0.5, Double(y) + 0.5)
            var d = Double.infinity
            for q in points { let v = p - q; d = min(d, (v * v).sum()) }
            d = d.squareRoot()
            if d <= r { inside[y * w + x] = true; covered.append(SIMD2(x, y)) } else if d <= r * 1.6 + 2 { ring.append(SIMD2(x, y)) }
        } }
        guard ring.count > 3 else { return nil }
        func some(_ all: [SIMD2<Int>], _ count: Int) -> [SIMD2<Int>] { stride(from: 0, to: all.count, by: max(all.count / count, 1)).map { all[$0] } }
        /// `nil` when the source would leave the photo or touch the spot itself.
        func cost(_ dx: Int, _ dy: Int, _ samples: [SIMD2<Int>], _ body: [SIMD2<Int>]) -> Double? {
            for p in body {
                let x = p.x + dx, y = p.y + dy
                if x < 0 || y < 0 || x >= w || y >= h || inside[y * w + x] { return nil }
            }
            var sum = SIMD3<Float>.zero, squares: Float = 0, n: Float = 0
            for p in samples {
                let x = p.x + dx, y = p.y + dy
                if x < 0 || y < 0 || x >= w || y >= h || inside[y * w + x] { continue }
                let d = seen[p.y * w + p.x] - seen[y * w + x]
                sum += d; squares += (d * d).sum(); n += 1
            }
            guard n > Float(samples.count) * 0.6 else { return nil }
            // Healing corrects an even difference, so only the rest counts fully.
            let even = (sum * sum).sum() / (n * n), distance = Double(dx * dx + dy * dy).squareRoot() / Double(max(w, h))
            return Double(squares / n - even * (mode == .heal ? 0.8 : 0)) + 0.0004 * distance
        }
        // A quick look everywhere, then an exact one around the best places.
        let step = max(Int(r / 2), max(w, h) / 50, 1), quickRing = some(ring, 40), quickBody = some(covered, 24)
        var found: [(cost: Double, dx: Int, dy: Int)] = []
        for dy in stride(from: -h, through: h, by: step) { for dx in stride(from: -w, through: w, by: step) {
            if let c = cost(dx, dy, quickRing, quickBody) { found.append((c, dx, dy)) }
        } }
        found.sort { $0.cost < $1.cost }
        let exactRing = some(ring, 160), exactBody = some(covered, 160), fine = max(step / 3, 1)
        var best: (cost: Double, dx: Int, dy: Int)?
        for place in found.prefix(8) {
            for dy in stride(from: place.dy - step, through: place.dy + step, by: fine) { for dx in stride(from: place.dx - step, through: place.dx + step, by: fine) {
                if let c = cost(dx, dy, exactRing, exactBody), c < best?.cost ?? .infinity { best = (c, dx, dy) }
            } }
        }
        guard let best else { return nil }
        return CGPoint(x: Double(best.dx) / scale / photo.width, y: -Double(best.dy) / scale / photo.height)
    }
}
