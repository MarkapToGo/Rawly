import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ExportSettings: Codable, Hashable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable, Identifiable {
        case heic, jpeg, png, tiff
        public var id: String { rawValue }
        public var type: UTType {
            switch self { case .heic: .heic; case .jpeg: .jpeg; case .png: .png; case .tiff: .tiff }
        }
        public var hasQuality: Bool { self == .heic || self == .jpeg }
    }
    public enum Space: String, Codable, CaseIterable, Sendable, Identifiable {
        case displayP3, sRGB
        public var id: String { rawValue }
        var cgColorSpace: CGColorSpace { CGColorSpace(name: self == .sRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3)! }
    }

    public var format = Format.heic
    public var quality = 0.9
    /// Longest edge in pixels. `nil` keeps the full size.
    public var longEdge: Int?
    public var space = Space.displayP3
    public var includesMetadata = true
    public var includesLocation = false
    /// Adds an HDR gain map to HEIC and JPEG files.
    public var hdr = false

    public init() {}

    public static let fullQuality = with { $0.quality = 1; $0.hdr = true }
    public static let instagramPost = with { $0.format = .jpeg; $0.longEdge = 1350; $0.space = .sRGB; $0.includesMetadata = false }
    public static let instagramStory = with { $0.format = .jpeg; $0.longEdge = 1920; $0.space = .sRGB; $0.includesMetadata = false }

    private static func with(_ change: (inout ExportSettings) -> Void) -> ExportSettings {
        var settings = ExportSettings()
        change(&settings)
        return settings
    }
}

extension RenderEngine {
    /// Renders the original at full resolution and writes a new file.
    public func export(_ source: PhotoSource, recipe: Recipe, settings: ExportSettings, keepsTransparency: Bool = true, to url: URL) throws {
        // Full-size stages take about 400 MB each. Without the pool they stay until the whole task ends, and iOS ends the app.
        defer { context.clearCaches(); LayerRenderer.clearCaches() }
        try autoreleasepool {
            let base = try decode(source, options: recipe.raw)
            defer { Retoucher.forget(base) }
            try export(base, properties: source.properties, recipe: recipe, settings: settings, keepsTransparency: keepsTransparency, to: url)
        }
    }

    func export(_ base: BaseImage, properties: [String: Any], recipe: Recipe, settings: ExportSettings, keepsTransparency: Bool = true, to url: URL) throws {
        let isTransparent = recipe.background?.style == .transparent && keepsTransparency && settings.format != .jpeg
        let hasGainMap = settings.hdr && !isTransparent && settings.format.hasQuality && base.headroom > 1.01
        let metadata = Self.metadata(properties, settings: settings)
        func sized(_ image: CIImage) -> CIImage {
            // JPEG and Photos know no transparency: white is what people expect there.
            let image = recipe.background?.style == .transparent && !isTransparent ? image.composited(over: CIImage(color: .white).cropped(to: image.extent)) : image
            let long = max(image.extent.width, image.extent.height)
            guard let target = settings.longEdge, CGFloat(target) < long else { return image }
            let factor = CGFloat(target) / long
            return image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
                .cropped(to: CGRect(x: 0, y: 0, width: (image.extent.width * factor).rounded(), height: (image.extent.height * factor).rounded()))
        }
        var stages = Pipeline.Options()
        stages.store = { image in autoreleasepool { self.stored(image) ?? image } }
        let image = sized(Pipeline.render(base, recipe, stages)).settingProperties(metadata)
        var options: [CIImageRepresentationOption: Any] = [:]
        if settings.format.hasQuality { options[CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)] = settings.quality }
        if hasGainMap { options[.hdrImage] = sized(Pipeline.render(base, recipe, { stages.hdr = true; return stages }())).settingContentHeadroom(Float(base.headroom)) }

        try write(image, settings: settings, isWide: !hasGainMap && !isTransparent, options: options, to: url)
    }

    private func write(_ image: CIImage, settings: ExportSettings, isWide: Bool, options: [CIImageRepresentationOption: Any], to url: URL) throws {
        let space = settings.space.cgColorSpace
        switch settings.format {
        case .jpeg: try context.writeJPEGRepresentation(of: image, to: url, colorSpace: space, options: options)
        case .heic where !isWide: try context.writeHEIFRepresentation(of: image, to: url, format: .RGBA8, colorSpace: space, options: options)
        case .heic: try context.writeHEIF10Representation(of: image, to: url, colorSpace: space, options: options)
        case .png: try context.writePNGRepresentation(of: image, to: url, format: .RGBA16, colorSpace: space, options: options)
        case .tiff: try context.writeTIFFRepresentation(of: image, to: url, format: .RGBA16, colorSpace: space, options: options)
        }
    }

    /// Like `export`, but two or four times larger, see `Upscaler`. Without an HDR gain map: the model knows only normal brightness.
    public func exportEnlarged(_ source: PhotoSource, recipe: Recipe, settings: ExportSettings, factor: Int, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        defer { context.clearCaches(); LayerRenderer.clearCaches() }
        let base = try decode(source, options: recipe.raw)
        defer { Retoucher.forget(base) }
        let isTransparent = recipe.background?.style == .transparent
        var opaque = recipe
        if isTransparent { opaque.background = nil }
        // Drawn after enlarging: sharp, and without the removed background in see-through parts.
        opaque.layers = []
        var stages = Pipeline.Options()
        stages.store = { image in autoreleasepool { self.stored(image) ?? image } }
        let small = Pipeline.render(base, opaque, stages)
        let flat = stored(small) ?? small
        // Everything needed so far is in `flat`. The model wants the memory.
        clearCaches()
        var large = try await Upscaler.enlarge(flat, factor: factor, engine: self, progress: progress)
        if isTransparent {
            var cutOut = recipe
            cutOut.layers = []
            let alpha = Pipeline.render(base, cutOut, stages).transformed(by: .init(scaleX: CGFloat(factor), y: CGFloat(factor)))
            large = large.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: large.extent), kCIInputMaskImageKey: alpha])
        }
        if !recipe.layers.isEmpty { large = Pipeline.layers(recipe, on: large, base: base) }
        if isTransparent, settings.format == .jpeg { large = large.composited(over: CIImage(color: .white).cropped(to: large.extent)) }
        var options: [CIImageRepresentationOption: Any] = [:]
        if settings.format.hasQuality { options[CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)] = settings.quality }
        try autoreleasepool {
            try write(large.settingProperties(Self.metadata(source.properties, settings: settings)), settings: settings, isWide: !isTransparent, options: options, to: url)
        }
    }

    /// Keeps camera data, drops everything that describes the old pixels.
    static func metadata(_ original: [String: Any], settings: ExportSettings) -> [String: Any] {
        var result: [String: Any] = [:]
        if settings.includesMetadata {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] {
                result[key as String] = original[key as String]
            }
            if var exif = result[kCGImagePropertyExifDictionary as String] as? [String: Any] {
                exif[kCGImagePropertyExifPixelXDimension as String] = nil
                exif[kCGImagePropertyExifPixelYDimension as String] = nil
                result[kCGImagePropertyExifDictionary as String] = exif
            }
            if var iptc = result[kCGImagePropertyIPTCDictionary as String] as? [String: Any], !settings.includesLocation {
                for key in [kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState,
                            kCGImagePropertyIPTCCountryPrimaryLocationName, kCGImagePropertyIPTCCountryPrimaryLocationCode] { iptc[key as String] = nil }
                result[kCGImagePropertyIPTCDictionary as String] = iptc
            }
            if var tiff = result[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
                tiff[kCGImagePropertyTIFFOrientation as String] = 1
                tiff[kCGImagePropertyTIFFCompression as String] = nil
                tiff[kCGImagePropertyTIFFPhotometricInterpretation as String] = nil
                result[kCGImagePropertyTIFFDictionary as String] = tiff
            }
        }
        if settings.includesLocation { result[kCGImagePropertyGPSDictionary as String] = original[kCGImagePropertyGPSDictionary as String] }
        result[kCGImagePropertyOrientation as String] = 1
        return result
    }
}
