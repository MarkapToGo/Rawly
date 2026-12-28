import CoreGraphics
import CoreImage
import Foundation
import Synchronization
import Vision

/// Softer skin, brighter eyes, whiter teeth and less shine for every face in the photo.
public struct Portrait: Codable, Hashable, Sendable {
    /// Outlines of one face, 0...1 in the photo before the crop, origin at the bottom left like all masks.
    public struct Face: Codable, Hashable, Sendable {
        var skin: [CGPoint] = []
        var eyes: [[CGPoint]] = []
        var brows: [[CGPoint]] = []
        var lips: [CGPoint] = []
        var mouth: [CGPoint] = []
        /// Width of the face as a part of the long edge.
        var width = 0.2
        /// Typical color of the skin, linear Display P3.
        var color: [Double] = [0.4, 0.25, 0.18]
    }

    public var faces: [Face]
    /// All 0...100.
    public var skin = 0.0, eyes = 0.0, teeth = 0.0, shine = 0.0

    public init(faces: [Face]) { self.faces = faces }

    var isActive: Bool { !faces.isEmpty && (skin != 0 || eyes != 0 || teeth != 0 || shine != 0) }

    // MARK: Finding

    /// The faces of a photo, the largest first. Tiny faces are left out: nothing in them could be improved.
    public static func find(in base: BaseImage, engine: RenderEngine) async throws -> Portrait {
        let photo = try AreaFinder.photo(base, engine: engine), size = CGSize(width: photo.width, height: photo.height)
        let found = try await DetectFaceLandmarksRequest().perform(on: photo).filter { $0.confidence > 0.5 }
        let small = SkyFinder.Small(photo)
        var faces: [Face] = []
        for observation in found {
            guard let marks = observation.landmarks, observation.boundingBox.width * size.width > 40 else { continue }
            func points(_ region: FaceObservation.Landmarks2D.Region) -> [CGPoint] {
                region.pointsInImageCoordinates(size, origin: .lowerLeft).map { CGPoint(x: $0.x / size.width, y: $0.y / size.height) }
            }
            if let face = face(contour: points(marks.faceContour), eyes: [points(marks.leftEye), points(marks.rightEye)], brows: [points(marks.leftEyebrow), points(marks.rightEyebrow)],
                               lips: points(marks.outerLips), mouth: points(marks.innerLips), size: size, colors: small) { faces.append(face) }
        }
        guard !faces.isEmpty else { throw AreaFinder.Failure.nothingFound }
        // Every face needs space in the edit that Photos stores.
        return Portrait(faces: Array(faces.sorted { $0.width > $1.width }.prefix(8)))
    }

    /// The contour runs from ear to ear around the chin. The forehead has no points and is added as half an oval.
    static func face(contour: [CGPoint], eyes: [[CGPoint]], brows: [[CGPoint]], lips: [CGPoint], mouth: [CGPoint], size: CGSize, colors: SkyFinder.Small?) -> Face? {
        guard contour.count >= 5, let first = contour.first, let last = contour.last else { return nil }
        func pixel(_ p: CGPoint) -> SIMD2<Double> { SIMD2(p.x * size.width, p.y * size.height) }
        let a = pixel(first), b = pixel(last), middle = (a + b) / 2, side = (b - a) / 2, half = (side * side).sum().squareRoot()
        guard half > 4 else { return nil }
        let chin = contour.map(pixel).max { (($0 - middle) * ($0 - middle)).sum() < (($1 - middle) * ($1 - middle)).sum() }!
        var up = SIMD2(-side.y, side.x) / half
        if (up * (chin - middle)).sum() > 0 { up = -up }
        let forehead = (1..<16).map { i in
            let angle = Double(i) / 16 * .pi, p = middle + side * cos(angle) + up * half * 1.1 * sin(angle)
            return CGPoint(x: p.x / size.width, y: p.y / size.height)
        }
        // Four digits are finer than a pixel of the preview.
        func short(_ points: [CGPoint]) -> [CGPoint] { points.map { CGPoint(x: ($0.x * 10000).rounded() / 10000, y: ($0.y * 10000).rounded() / 10000) } }
        var face = Face()
        face.skin = short(contour + forehead)
        face.eyes = eyes.filter { $0.count > 2 }.map(short)
        face.brows = brows.filter { $0.count > 1 }.map(short)
        face.lips = short(lips)
        face.mouth = short(mouth)
        face.width = half * 2 / max(size.width, size.height)
        if let colors, let color = skinColor(face, colors) { face.color = color }
        return face
    }

    /// The middle color between eyes and mouth, without the darkest and brightest places.
    private static func skinColor(_ face: Face, _ photo: SkyFinder.Small) -> [Double]? {
        let path = CGMutablePath()
        path.addLines(between: face.skin)
        path.closeSubpath()
        var inside: [SIMD3<Float>] = []
        for y in 0..<photo.height { for x in 0..<photo.width where path.contains(CGPoint(x: (Double(x) + 0.5) / Double(photo.width), y: 1 - (Double(y) + 0.5) / Double(photo.height))) { inside.append(photo.colors[y * photo.width + x]) } }
        guard inside.count >= 6 else { return nil }
        let sorted = inside.sorted { $0.sum() < $1.sum() }, middle = sorted[(sorted.count / 3)..<(sorted.count * 4 / 5)]
        let mean = middle.reduce(SIMD3<Float>.zero, +) / Float(middle.count)
        func linear(_ v: Float) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return [linear(mean.x), linear(mean.y), linear(mean.z)]
    }

    // MARK: Showing

    private struct Stored { let faces: [Face]; let width: Int; let height: Int; let image: CIImage }
    private static let maps = Mutex<[Stored]>([])

    /// Red: skin, green: eyes, blue: teeth.
    static func map(_ faces: [Face], photo: CGSize) -> CIImage {
        let factor = 1536 / max(photo.width, photo.height, 1), width = max(Int(photo.width * factor), 1), height = max(Int(photo.height * factor), 1)
        if let known = maps.withLock({ $0.first { $0.faces == faces && $0.width == width && $0.height == height }?.image }) { return known }
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func fill(_ points: [CGPoint], _ color: (CGFloat, CGFloat, CGFloat), rim: Double = 0) {
            guard points.count > 1 else { return }
            context.addLines(between: points.map { CGPoint(x: $0.x * Double(width), y: $0.y * Double(height)) })
            context.closePath()
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.setStrokeColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.setLineWidth(rim * 1536)
            context.setLineJoin(.round)
            context.drawPath(using: rim > 0 ? .fillStroke : .fill)
        }
        for face in faces { fill(face.skin, (1, 0, 0)) }
        for face in faces {
            // Everything with clear lines keeps them, with some distance.
            for eye in face.eyes { fill(eye, (0, 0, 0), rim: face.width * 0.09) }
            for brow in face.brows { fill(brow, (0, 0, 0), rim: face.width * 0.05) }
            fill(face.lips, (0, 0, 0), rim: face.width * 0.04)
            for eye in face.eyes { fill(eye, (0, 1, 0)) }
            fill(face.mouth, (0, 0, 1))
        }
        let image = CIImage(cgImage: context.makeImage()!, options: [.colorSpace: NSNull()])
        let soft = image.clampedToExtent().applyingGaussianBlur(sigma: max((faces.first?.width ?? 0.1) * 1536 * 0.012, 0.8)).cropped(to: image.extent)
        let result = RenderEngine.shared.stored(soft, format: kCVPixelFormatType_32BGRA, isData: true) ?? soft
        maps.withLock { if $0.count >= 4 { $0.removeFirst() }; $0.append(Stored(faces: faces, width: width, height: height, image: result)) }
        return result
    }

    func apply(to image: CIImage) -> CIImage {
        guard isActive, let face = faces.first else { return image }
        let extent = image.extent, long = max(extent.width, extent.height), map = Self.map(faces, photo: extent.size)
        let fitted = map.clampedToExtent().transformed(by: .init(scaleX: extent.width / map.extent.width, y: extent.height / map.extent.height)).cropped(to: extent)
        let clamped = image.clampedToExtent(), size = face.width * long
        // Between pores and the shape of the face lies what makes skin look uneven.
        let fine = clamped.applyingGaussianBlur(sigma: max(size * 0.0035, 0.1)).cropped(to: extent), wide = clamped.applyingGaussianBlur(sigma: max(size * 0.04, 0.2)).cropped(to: extent)
        return Kernels.color("portrait", extent, [image, fine, wide, fitted, CIVector(x: face.color[0], y: face.color[1], z: face.color[2]),
                                                  CIVector(x: skin / 100, y: eyes / 100, z: teeth / 100, w: shine / 100)])
    }
}
