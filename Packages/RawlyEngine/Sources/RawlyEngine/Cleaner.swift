import CoreImage
import CryptoKit
import Foundation

/// Noise reduction with the super resolution model of the system. At half the size four pixels become one and the noise averages out;
/// the model then rebuilds edges and fine lines. On photos with added noise this was 3 to 5 dB closer to the clean photo than the filter `denoise`.
///
/// The cleaned photo is computed once and kept in the caches folder. The system may delete it, then it is computed again.
public enum Cleaner {
    static let folder = URL.cachesDirectory.appending(path: "app.rawly.cleaned")
    public static var isAvailable: Bool { Upscaler.isAvailable }

    /// The same photo with the same RAW decoder always gets the same file.
    static func file(for source: PhotoSource, options: RawOptions, in folder: URL = folder) -> URL? {
        guard let handle = try? FileHandle(forReadingFrom: source.url), let size = try? handle.seekToEnd() else { return nil }
        defer { try? handle.close() }
        var hash = SHA256()
        for part in 0..<4 {
            try? handle.seek(toOffset: size / 4 * UInt64(part))
            if let data = try? handle.read(upToCount: 65536) { hash.update(data: data) }
        }
        hash.update(data: Data("1 \(size) \(source.isRAW ? options.decoderVersion ?? "" : "") \(source.isRAW ? options.lensCorrection.map(String.init) ?? "" : "")".utf8))
        return folder.appending(path: hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined() + ".heic")
    }

    public static func isReady(_ source: PhotoSource, options: RawOptions) -> Bool {
        file(for: source, options: options).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Does nothing when the cleaned photo exists already.
    public static func prepare(_ source: PhotoSource, options: RawOptions, engine: RenderEngine, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard let file = file(for: source, options: options) else { throw PhotoError.unreadable }
        guard !FileManager.default.fileExists(atPath: file.path) else { return }
        guard isAvailable else { throw Upscaler.Failure.notAvailable }
        let result = try await clean(engine.decode(source, options: options).image, engine: engine, progress: progress)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        makeRoom()
        let temporary = folder.appending(path: UUID().uuidString)
        try engine.context.writeHEIF10Representation(of: result, to: temporary, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                     options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.95])
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
        engine.clearCaches()
    }

    /// `image` starts at zero.
    static func clean(_ image: CIImage, engine: RenderEngine, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CIImage {
        let extent = image.extent
        // Color noise has large spots that survive half the size.
        var gentle = Recipe()
        gentle[.noiseLuminance] = 50; gentle[.noiseColor] = 50
        let first = Pipeline.denoise(image, gentle, scale: 1)
        let size = CGSize(width: (extent.width / 2).rounded(.up), height: (extent.height / 2).rounded(.up))
        let half = first.clampedToExtent().transformed(by: .init(scaleX: 0.5, y: 0.5), highQualityDownsample: true).cropped(to: CGRect(origin: .zero, size: size))
        return try await Upscaler.enlarge(engine.stored(half) ?? half, factor: 2, engine: engine, progress: progress).clampedToExtent().cropped(to: extent)
    }

    /// Keeps the newest twenty.
    private static func makeRoom() {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for old in files.sorted(by: { date($0) > date($1) }).dropFirst(19) { try? FileManager.default.removeItem(at: old) }
    }

    /// The cleaned photo in the size of `base`, when it was computed before.
    static func image(for source: PhotoSource, options: RawOptions, size: CGSize, engine: RenderEngine) -> CIImage? {
        guard let file = file(for: source, options: options), FileManager.default.fileExists(atPath: file.path), let full = CIImage(contentsOf: file), full.extent.width > 0 else { return nil }
        let fitted = full.clampedToExtent().transformed(by: .init(scaleX: size.width / full.extent.width, y: size.height / full.extent.height), highQualityDownsample: size.width < full.extent.width)
            .cropped(to: CGRect(origin: .zero, size: size))
        return size.width * size.height < 9_000_000 ? engine.stored(fitted) ?? fitted : fitted
    }
}
