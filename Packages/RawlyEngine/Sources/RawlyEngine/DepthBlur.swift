import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Blur that grows with the distance, like behind a fast lens.
/// Portrait photos carry their own depth map. For all others the distance is estimated from where the subject stands.
enum DepthBlur {
    /// Disparity of a photo as 0 (far) ... 1 (near), stretched to `size`. Disparity is what counts for a lens: blur grows evenly with its difference.
    static func map(of source: PhotoSource, engine: RenderEngine) -> CIImage? {
        guard !source.isRAW, let raw = CIImage(contentsOf: source.url, options: [.auxiliaryDisparity: true]) else { return nil }
        let upright = raw.oriented(source.orientation), extent = upright.extent
        guard extent.width > 16, extent.height > 16 else { return nil }
        let moved = upright.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
        let w = min(Int(extent.width), 96), h = max(Int(extent.height * Double(w) / extent.width), 1)
        let values = numbers(moved, w, h, engine).filter { $0.isFinite }.sorted()
        guard values.count > 100 else { return nil }
        // Single wrong pixels must not decide about the range.
        let far = values[values.count / 50], near = values[values.count * 49 / 50]
        guard near - far > 0.02 else { return nil }
        let scale = CGFloat(1 / (near - far))
        let even = moved.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: scale, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                                                                    "inputBiasVector": CIVector(x: -CGFloat(far) * scale, y: -CGFloat(far) * scale, z: -CGFloat(far) * scale, w: 0)])
            .applyingFilter("CIColorClamp")
        return engine.stored(even.clampedToExtent().applyingGaussianBlur(sigma: 1.2).cropped(to: CGRect(origin: .zero, size: extent.size)), isData: true)
    }

    private static func numbers(_ image: CIImage, _ w: Int, _ h: Int, _ engine: RenderEngine) -> [Float] {
        var values = [SIMD4<Float>](repeating: .zero, count: w * h)
        let small = image.clampedToExtent().transformed(by: .init(scaleX: CGFloat(w) / image.extent.width, y: CGFloat(h) / image.extent.height))
        engine.context.render(small, toBitmap: &values, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: nil)
        return values.map(\.x)
    }

    /// Where the subject is: its disparity, and the height of its lowest point (0 at the bottom of the photo).
    static func place(of subject: MaskShape, in base: BaseImage, engine: RenderEngine) -> (focus: Double?, ground: Double) {
        let w = 96, h = max(Int(96 * base.image.extent.height / base.image.extent.width), 1)
        let matte = numbers(MaskRenderer.matte(Mask(id: "place", parts: [MaskPart(shape: subject)]), base), w, h, engine)
        // The first row of the bitmap is the top of the photo.
        let lowest = (0..<h).last { row in (0..<w).count { matte[row * w + $0] > 0.5 } >= 2 }
        let ground = lowest.map { 1 - Double($0 + 1) / Double(h) } ?? 0
        guard let depth = base.depth else { return (nil, ground) }
        let distances = numbers(depth, w, h, engine), inside = zip(distances, matte).filter { $1 > 0.8 && $0.isFinite }.map(\.0).sorted()
        return (inside.isEmpty ? nil : Double(inside[inside.count / 2]), ground)
    }

    /// 0: sharp, 1: full blur. In the pixels of the photo before the crop.
    static func amount(_ background: Background, _ base: BaseImage) -> CIImage {
        let extent = base.image.extent
        if let depth = base.depth, let focus = background.focus {
            let fitted = depth.clampedToExtent().transformed(by: .init(scaleX: extent.width / depth.extent.width, y: extent.height / depth.extent.height)).cropped(to: extent)
            return Kernels.color("depthAmount", extent, [fitted, focus, max(focus, 1 - focus, 0.3)])
        }
        // Cut off at the bottom: nobody sees the ground, so everything behind is far away.
        let ground = background.ground ?? 0
        return Kernels.color("groundAmount", extent, [ground < 0.03 ? -1 : ground * extent.height + extent.minY, extent.height * 0.32])
    }

    /// `around`: the photo without the subject, with empty places.
    static func blurred(_ around: CIImage, amount: CIImage, over image: CIImage, radius: CGFloat) -> CIImage {
        let extent = image.extent
        let levels = [0.25, 0.5, 1].map { part -> CIImage in
            // A wide blur has no small details, so it can be computed small.
            let r = radius * part, factor = min(10 / max(r, 1), 1)
            let small = around.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
            let disc = CIFilter.discBlur()
            disc.inputImage = small
            disc.radius = Float(max(r * factor, 0.5))
            let soft = (disc.outputImage ?? small).applyingGaussianBlur(sigma: 1)
            return Kernels.color("filled", extent, [soft.transformed(by: .init(scaleX: 1 / factor, y: 1 / factor)).cropped(to: extent), image])
        }
        return Kernels.color("depthMix", extent, [image, levels[0], levels[1], levels[2], amount])
    }
}
