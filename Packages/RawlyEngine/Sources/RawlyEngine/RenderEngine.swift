import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Metal

/// Owns the one `CIContext` of the app.
public final class RenderEngine: @unchecked Sendable {
    public static let shared = RenderEngine()

    public let device: (any MTLDevice)?
    public let context: CIContext

    public init() {
        device = MTLCreateSystemDefaultDevice()
        let options: [CIContextOption: Any] = [
            .workingColorSpace: Pipeline.workingSpace,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "Rawly",
        ]
        context = device.map { CIContext(mtlDevice: $0, options: options) } ?? CIContext(options: options)
    }

    /// Compiles the kernels ahead of the first photo.
    public func warmUp() { _ = Kernels.all }
    public func clearCaches() { context.clearCaches(); MaskRenderer.clearCaches(); Retoucher.clearCaches(); LayerRenderer.clearCaches() }

    /// Renders into memory. Gray formats hold plain numbers, all others colors of the working space.
    func stored(_ image: CIImage, format: OSType = kCVPixelFormatType_64RGBAHalf, isData: Bool = false) -> CIImage? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height), format,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        let isGray = isData || format == kCVPixelFormatType_OneComponent8
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = isGray ? nil : Pipeline.workingSpace
        guard (try? context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()) != nil else { return nil }
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: isGray ? NSNull() : Pipeline.workingSpace])
    }

    /// Decodes once into memory, so slider changes never touch the file again.
    public func decode(_ source: PhotoSource, options: RawOptions, longEdge: CGFloat? = nil) throws -> BaseImage {
        let long = max(source.fullSize.width, source.fullSize.height)
        let scale = min((longEdge ?? long) / long, 1)
        let lazy = try source.image(options: options, scale: scale)
        let width = Int(lazy.extent.width.rounded()), height = Int(lazy.extent.height.rounded())
        guard width > 0, height > 0 else { throw PhotoError.unreadable }

        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
        guard let buffer else { throw PhotoError.renderFailed }
        CVBufferSetAttachment(buffer, kCVImageBufferCGColorSpaceKey, Pipeline.workingSpace, .shouldPropagate)
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = Pipeline.workingSpace
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        _ = try context.startTask(toRender: lazy, from: bounds, to: destination, at: .zero).waitUntilCompleted()
        let image = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: Pipeline.workingSpace])
        var base = BaseImage(image: image, scale: CGFloat(width) / source.fullSize.width, fullSize: source.fullSize, headroom: headroom(of: image, declared: CGFloat(lazy.contentHeadroom)))
        base.depth = DepthBlur.map(of: source, engine: self)
        base.clean = Cleaner.image(for: source, options: options, size: image.extent.size, engine: self)
        return base
    }

    /// A small copy in memory, for many quick thumbnails.
    public func reduced(_ base: BaseImage, longEdge: CGFloat) -> BaseImage? {
        let factor = min(longEdge / max(base.image.extent.width, base.image.extent.height), 1)
        let size = CGSize(width: max((base.image.extent.width * factor).rounded(), 1), height: max((base.image.extent.height * factor).rounded(), 1))
        let small = base.image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
        guard let cg = context.createCGImage(small, from: CGRect(origin: .zero, size: size), format: .RGBAh, colorSpace: Pipeline.workingSpace) else { return nil }
        var copy = BaseImage(image: CIImage(cgImage: cg), scale: base.scale * factor, fullSize: base.fullSize, headroom: base.headroom)
        copy.depth = base.depth
        if let clean = base.clean {
            copy.clean = stored(clean.clampedToExtent().transformed(by: .init(scaleX: size.width / clean.extent.width, y: size.height / clean.extent.height), highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: size)))
        }
        return copy
    }

    public func thumbnail(_ base: BaseImage, recipe: Recipe) -> CGImage? {
        let image = Pipeline.render(base, recipe)
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
    }

    private func headroom(of image: CIImage, declared: CGFloat) -> CGFloat {
        let filter = CIFilter.areaMaximum()
        filter.inputImage = image
        filter.extent = image.extent
        guard let output = filter.outputImage else { return 1 }
        let p = pixel(output, at: .zero)
        let peak = CGFloat(max(p.x, p.y, p.z))
        guard peak > 1.02 else { return 1 }
        return min(max(declared, peak), 8)
    }

    /// One linear working-space pixel.
    public func pixel(_ image: CIImage, at point: CGPoint) -> SIMD4<Float> {
        var value = SIMD4<Float>()
        context.render(image, toBitmap: &value, rowBytes: 16, bounds: CGRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1),
                       format: .RGBAf, colorSpace: Pipeline.workingSpace)
        return value
    }

    /// Average color around a point of the unedited photo, for the white balance eyedropper.
    public func averageColor(_ base: BaseImage, at point: CGPoint, radius: CGFloat = 4) -> SIMD3<Double> {
        let filter = CIFilter.areaAverage()
        filter.inputImage = base.image
        filter.extent = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2).intersection(base.image.extent)
        guard !filter.extent.isEmpty, let output = filter.outputImage else { return .zero }
        let p = pixel(output, at: .zero)
        return SIMD3(Double(p.x), Double(p.y), Double(p.z))
    }

    /// 256 bins for red, green and blue in display brightness, scaled so the tallest inner bin is 1.
    public func histogram(_ image: CIImage) -> [SIMD3<Float>] {
        let long = max(image.extent.width, image.extent.height)
        let factor = min(512 / long, 1)
        let small = image.transformed(by: .init(scaleX: factor, y: factor))
        let w = max(Int(small.extent.width), 1), h = max(Int(small.extent.height), 1)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &pixels, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))
        var bins = [SIMD3<Float>](repeating: .zero, count: 256)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            for c in 0..<3 { bins[Int(pixels[i + c])][c] += 1 }
        }
        let peak = max(bins[1..<255].map { $0.max() }.max() ?? 1, 1)
        return bins.map { ($0 / peak).clamped(lowerBound: .zero, upperBound: .one) }
    }
}
