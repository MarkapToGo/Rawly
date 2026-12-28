import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PhotoError: Error {
    case unreadable
    case renderFailed
}

/// An original photo. It is only ever read.
public final class PhotoSource: @unchecked Sendable {
    public let url: URL
    public let isRAW: Bool
    /// Upright size of the full photo.
    public let fullSize: CGSize
    public let properties: [String: Any]
    public let supportsLensCorrection: Bool
    /// Best decoder for this file, e.g. "9.dng". `nil` for ordinary photos.
    public let preferredDecoder: String?
    let orientation: CGImagePropertyOrientation

    public init(url: URL) throws {
        self.url = url
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source) as String? else { throw PhotoError.unreadable }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [String: Any] ?? [:]
        self.properties = properties
        let raw = UTType(type)?.conforms(to: .rawImage) == true ? CIRAWFilter(imageURL: url) : nil
        isRAW = raw != nil
        orientation = (properties[kCGImagePropertyOrientation as String] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        if let raw {
            supportsLensCorrection = raw.isLensCorrectionSupported
            preferredDecoder = Self.best(raw.supportedDecoderVersions)?.rawValue
            fullSize = Self.upright(raw.nativeSize, raw.orientation)
        } else {
            supportsLensCorrection = false
            preferredDecoder = nil
            guard let w = properties[kCGImagePropertyPixelWidth as String] as? Double, let h = properties[kCGImagePropertyPixelHeight as String] as? Double
            else { throw PhotoError.unreadable }
            fullSize = Self.upright(CGSize(width: w, height: h), orientation)
        }
    }

    private static func upright(_ size: CGSize, _ orientation: CGImagePropertyOrientation) -> CGSize {
        orientation.rawValue >= 5 ? CGSize(width: size.height, height: size.width) : size
    }

    /// Version 9 is opt-in, so the default of the filter is not enough.
    private static func best(_ versions: [CIRAWDecoderVersion]) -> CIRAWDecoderVersion? {
        versions.first { $0 == .version9 || $0 == .version9DNG } ?? versions.last
    }

    /// Fetches Apple's RAW 9 model when the system does not have it yet. Returns the decoder that can be used now.
    public func prepareDecoder(pinned: String?, timeout: TimeInterval = 30) async -> String? {
        guard isRAW, let raw = CIRAWFilter(imageURL: url) else { return nil }
        let versions = raw.supportedDecoderVersions
        let wanted = pinned.map { CIRAWDecoderVersion(rawValue: $0) }.flatMap { versions.contains($0) ? $0 : nil } ?? Self.best(versions)
        guard let wanted else { return nil }
        guard wanted == .version9 || wanted == .version9DNG else { return wanted.rawValue }
        raw.decoderVersion = wanted
        let ready = await withCheckedContinuation { done in
            _ = raw.downloadResources(timeout: timeout) { done.resume(returning: $0 == nil) }
        }
        // Some systems list version 9 but cannot run it, the simulator for example. Then there is no image.
        return ready && raw.outputImage != nil ? wanted.rawValue : versions.last { $0 != .version9 && $0 != .version9DNG }?.rawValue
    }

    /// Lazy image in full or reduced size. Nothing is decoded until it is rendered.
    func image(options: RawOptions, scale: CGFloat) throws -> CIImage {
        var image: CIImage
        if isRAW {
            guard let raw = CIRAWFilter(imageURL: url) else { throw PhotoError.unreadable }
            let versions = raw.supportedDecoderVersions
            if let name = options.decoderVersion ?? preferredDecoder, versions.contains(CIRAWDecoderVersion(rawValue: name)) {
                raw.decoderVersion = CIRAWDecoderVersion(rawValue: name)
            }
            raw.scaleFactor = Float(scale)
            raw.extendedDynamicRangeAmount = 1
            if let lens = options.lensCorrection, raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = lens }
            var output = raw.outputImage
            if output == nil, let older = versions.last(where: { $0 != .version9 && $0 != .version9DNG }) {
                raw.decoderVersion = older
                output = raw.outputImage
            }
            guard let output else { throw PhotoError.unreadable }
            image = output
        } else {
            guard let full = CIImage(contentsOf: url, options: [.applyOrientationProperty: true, .expandToHDR: true]) else { throw PhotoError.unreadable }
            image = scale < 1 ? full.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
                .cropped(to: CGRect(x: 0, y: 0, width: (full.extent.width * scale).rounded(), height: (full.extent.height * scale).rounded())) : full
        }
        return image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}
