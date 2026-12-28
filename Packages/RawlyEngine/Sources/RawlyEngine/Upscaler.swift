import CoreImage
import CoreVideo
import Foundation
#if !targetEnvironment(simulator)
import VideoToolbox
#endif

/// Makes photos larger with the super resolution model of the system. The model works on pieces of one size and always makes them
/// four times larger; for a factor of two the result is scaled down again, which keeps more detail than enlarging directly.
public enum Upscaler {
    public enum Failure: Error { case notAvailable, tooLarge }

    /// More does not fit into the memory of an iPhone.
    public static let largestResult = 52_000_000.0
    // With pieces of 1280 x 960 iOS ended the app for its memory, and the Mac was five times slower.
    static let tile = (width: 640, height: 480)
    static let overlap = 32

    /// The factors that make sense for a result of this size.
    public static func factors(for size: CGSize) -> [Int] { [2, 4].filter { size.width * size.height * Double($0 * $0) <= largestResult } }

    /// How many pieces a length is cut into, and where they start.
    static func starts(length: Int, piece: Int) -> [Int] {
        guard length > piece else { return [0] }
        let step = piece - overlap, count = (length - overlap + step - 1) / step
        return (0..<count).map { min($0 * step, length - piece) }
    }

    #if targetEnvironment(simulator)
    public static var isAvailable: Bool { false }
    static func enlarge(_ image: CIImage, factor: Int, engine: RenderEngine, progress: @escaping @Sendable (Double) -> Void) async throws -> CIImage { throw Failure.notAvailable }
    #else
    public static var isAvailable: Bool { VTSuperResolutionScalerConfiguration.isSupported }

    /// `image` starts at zero and has no transparent parts.
    static func enlarge(_ image: CIImage, factor: Int, engine: RenderEngine, progress: @escaping @Sendable (Double) -> Void) async throws -> CIImage {
        guard isAvailable, let configuration = VTSuperResolutionScalerConfiguration(
            frameWidth: tile.width, frameHeight: tile.height, scaleFactor: 4, inputType: .image, usePrecomputedFlow: false,
            qualityPrioritization: .normal, revision: VTSuperResolutionScalerConfiguration.defaultRevision) else { throw Failure.notAvailable }
        let width = Int(image.extent.width), height = Int(image.extent.height)
        guard Double(width * height * factor * factor) <= largestResult else { throw Failure.tooLarge }
        // The system loads the model from Apple once and keeps it outside the app.
        if configuration.configurationModelStatus != .ready { try await configuration.downloadConfigurationModel() }

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: configuration)
        defer { processor.endSession() }
        let small = try buffer(tile.width, tile.height, configuration.sourcePixelBufferAttributes), large = try buffer(tile.width * 4, tile.height * 4, configuration.destinationPixelBufferAttributes)
        let result = try buffer(width * factor, height * factor, [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_ARGB2101010LEPacked])
        let space = CGColorSpace(name: CGColorSpace.displayP3)!
        let columns = starts(length: width, piece: tile.width), rows = starts(length: height, piece: tile.height)
        let source = image.clampedToExtent(), scale = Double(factor) / 4, half = overlap / 2
        var done = 0
        for y in rows {
            for x in columns {
                try Task.checkCancellation()
                autoreleasepool { engine.context.render(source.transformed(by: .init(translationX: -Double(x), y: -Double(y))), to: small, bounds: CGRect(x: 0, y: 0, width: tile.width, height: tile.height), colorSpace: space) }
                guard let from = VTFrameProcessorFrame(buffer: small, presentationTimeStamp: .zero), let to = VTFrameProcessorFrame(buffer: large, presentationTimeStamp: .zero),
                      let parameters = VTSuperResolutionScalerParameters(sourceFrame: from, previousFrame: nil, previousOutputFrame: nil, opticalFlow: nil, submissionMode: .random, destinationFrame: to)
                else { throw Failure.notAvailable }
                try await processor.process(parameters: parameters)
                // Half of the overlap belongs to each neighbor.
                let left = x == 0 ? 0 : x + half, bottom = y == 0 ? 0 : y + half
                let right = min(x + tile.width >= width ? width : x + tile.width - half, width), top = min(y + tile.height >= height ? height : y + tile.height - half, height)
                let area = CGRect(x: left * factor, y: bottom * factor, width: (right - left) * factor, height: (top - bottom) * factor)
                let piece = CIImage(cvPixelBuffer: large, options: [.colorSpace: space]).clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
                    .transformed(by: .init(translationX: Double(x * factor), y: Double(y * factor))).cropped(to: area)
                try autoreleasepool {
                    let destination = CIRenderDestination(pixelBuffer: result)
                    destination.colorSpace = space
                    _ = try engine.context.startTask(toRender: piece, from: area, to: destination, at: area.origin).waitUntilCompleted()
                }
                engine.context.clearCaches()
                done += 1
                progress(Double(done) / Double(rows.count * columns.count))
            }
        }
        return CIImage(cvPixelBuffer: result, options: [.colorSpace: space])
    }

    private static func buffer(_ width: Int, _ height: Int, _ attributes: [String: Any]) throws -> CVPixelBuffer {
        var all = attributes, result: CVPixelBuffer?
        all[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        all[kCVPixelBufferMetalCompatibilityKey as String] = true
        var format = all[kCVPixelBufferPixelFormatTypeKey as String]
        if let several = format as? [Any] { format = several.first }
        guard let format = (format as? NSNumber)?.uint32Value, CVPixelBufferCreate(nil, width, height, format, all as CFDictionary, &result) == kCVReturnSuccess, let result else { throw Failure.notAvailable }
        return result
    }
    #endif
}
