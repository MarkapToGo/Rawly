import CoreGraphics
import CoreImage
import CryptoKit
import Foundation
import ImageIO
import Synchronization

/// Other pictures that an edit uses: own skies and layers. The recipe only holds the name, the file stays in the app's folder.
/// The name comes from the content, so the same picture is stored once.
public final class PictureStore: Sendable {
    public static let shared = PictureStore()
    /// Enough for a whole 48 MP photo to look sharp behind or on top of something, and small enough for five of them in memory.
    static let longEdge = 4096
    /// Different pictures in the layers of one photo. Together with a sky all of them stay in memory.
    public static let mostLayers = 5
    private static let mostLoaded = mostLayers + 1

    private struct State { var folder: URL; var loaded: [(id: String, image: CIImage)] = [] }
    private let state: Mutex<State>

    init(folder: URL = URL.applicationSupportDirectory.appending(path: "app.rawly.editor/Pictures")) { state = Mutex(State(folder: folder)) }

    public var folder: URL { state.withLock { $0.folder } }

    /// Copies a picture, upright and in Display P3. Transparency is kept.
    public func add(_ url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source),
                                                              [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: Self.longEdge] as CFDictionary)
        else { throw PhotoError.unreadable }
        return try add(image)
    }

    public func add(_ image: CGImage) throws -> String {
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let picture = CIImage(cgImage: image), space = CGColorSpace(name: CGColorSpace.displayP3)!, context = RenderEngine.shared.context
        let data = hasAlpha ? context.pngRepresentation(of: picture, format: .RGBA8, colorSpace: space)
            : context.heifRepresentation(of: picture, format: .RGBA8, colorSpace: space, options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92])
                ?? context.pngRepresentation(of: picture, format: .RGBA8, colorSpace: space)
        guard let data else { throw PhotoError.renderFailed }
        let id = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() + (hasAlpha ? "a" : "")
        let url = url(id)
        if !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
        return id
    }

    private func url(_ id: String) -> URL { folder.appending(path: id.filter { $0.isHexDigit } + ".picture") }

    /// Only for pictures that no edit uses.
    public func remove(_ id: String) {
        state.withLock { $0.loaded.removeAll { $0.id == id } }
        try? FileManager.default.removeItem(at: url(id))
    }

    public func contains(_ id: String) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    /// `nil` when the file is not on this device, for example because the edit was made on another one.
    public func image(_ id: String) -> CIImage? {
        // The picture used last goes to the end, so pictures of an earlier photo leave first.
        if let known = state.withLock({ state -> CIImage? in
            guard let i = state.loaded.firstIndex(where: { $0.id == id }) else { return nil }
            let entry = state.loaded.remove(at: i)
            state.loaded.append(entry)
            return entry.image
        }) { return known }
        guard let source = CGImageSourceCreateWithURL(url(id) as CFURL, nil), let cg = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let image = CIImage(cgImage: cg)
        state.withLock { if $0.loaded.count >= Self.mostLoaded { $0.loaded.removeFirst() }; $0.loaded.append((id, image)) }
        return image
    }
}
