import AVFoundation
import CoreImage

/// A video as the editor sees it. The file is only read.
public struct VideoSource: @unchecked Sendable {
    public let asset: AVAsset
    /// Upright size in pixels.
    public let size: CGSize
    public let duration: CMTime
    public let isHDR: Bool

    public enum Failure: Error { case noVideo }

    public init(asset: AVAsset) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let (natural, transform, characteristics) = try await track.load(.naturalSize, .preferredTransform, .mediaCharacteristics)
        let turned = CGRect(origin: .zero, size: natural).applying(transform)
        self.asset = asset
        size = CGSize(width: abs(turned.width), height: abs(turned.height))
        duration = try await asset.load(.duration)
        isHDR = characteristics.contains(.containsHDRVideo)
    }
}

/// Uses the photo pipeline for every frame, so a preset looks the same on photos and videos.
public enum VideoRenderer {
    /// Masks and retouching belong to one still picture and are left out.
    static func usable(_ recipe: Recipe) -> Recipe {
        var result = recipe
        result.masks = []; result.retouch = []; result.raw = RawOptions()
        result.portrait = nil; result.sky = nil; result.background = nil; result.cleaning = 0
        return result
    }

    /// Size after the crop. Video needs even numbers.
    public static func outputSize(_ source: VideoSource, recipe: Recipe) -> CGSize {
        let crop = GeometryPlan(recipe.geometry, source: source.size).crop
        return CGSize(width: max((crop.width / 2).rounded(.down) * 2, 2), height: max((crop.height / 2).rounded(.down) * 2, 2))
    }

    /// The kept part, always inside the video and at least a few frames long.
    public static func timeRange(_ source: VideoSource, recipe: Recipe) -> CMTimeRange {
        let whole = CMTimeRange(start: .zero, duration: source.duration)
        guard let clip = recipe.clip, clip.start.isFinite, clip.end.isFinite else { return whole }
        let start = min(max(clip.start, 0), max(source.duration.seconds - 0.1, 0)), end = min(max(clip.end, start + 0.1), source.duration.seconds)
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
    }

    /// `longEdge` computes smaller frames, for smooth playback while editing. The size of the video stays the same.
    public static func composition(_ source: VideoSource, recipe: Recipe, longEdge: CGFloat? = nil, engine: RenderEngine = .shared) async throws -> AVVideoComposition {
        try await composition(source, recipe: recipe, longEdge: longEdge, engine: engine, start: 0, speed: 1, path: Stabilizer.path(of: source))
    }

    /// `start` and `speed` lead from the time of the new clip back to the time of the original.
    private static func composition(_ source: VideoSource, recipe: Recipe, longEdge: CGFloat?, engine: RenderEngine, start: Double, speed: Double, path: CameraPath?) async throws -> AVVideoComposition {
        let plan = (recipe.motion?.stabilization).flatMap { $0 > 0 ? path?.plan(strength: $0) : nil }
        let recipe = usable(recipe), isHDR = source.isHDR, size = outputSize(source, recipe: recipe)
        let composition = try await AVVideoComposition(applyingFiltersTo: source.asset) { frame in
            let extent = frame.sourceImage.extent
            let factor = longEdge.map { min($0 / max(extent.width, extent.height), 1) } ?? 1
            var image = frame.sourceImage.transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
            if factor < 1 { image = image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
                .cropped(to: CGRect(x: 0, y: 0, width: (extent.width * factor).rounded(), height: (extent.height * factor).rounded())) }
            if let plan { image = plan.apply(to: image, at: start + frame.compositionTime.seconds * speed) }
            let base = BaseImage(image: image, scale: factor, fullSize: extent.size, headroom: isHDR ? hdrHeadroom : 1)
            var options = Pipeline.Options(hdr: isHDR)
            // Moving grain, like on film. A still pattern looks like a dirty lens.
            options.frame = Int((frame.compositionTime.seconds * 24).rounded(.down))
            var result = Pipeline.render(base, recipe, options)
            if result.extent.size != size {
                result = result.clampedToExtent().transformed(by: .init(scaleX: size.width / result.extent.width, y: size.height / result.extent.height)).cropped(to: CGRect(origin: .zero, size: size))
            }
            return AVCIImageFilteringResult(resultImage: result, ciContext: engine.context)
        }
        // A faster clip shows at most 60 pictures per second.
        let shortest = CMTime(value: 1, timescale: 60), isTooFast = speed > 1 && composition.frameDuration < shortest
        guard size != composition.renderSize || isTooFast else { return composition }
        // The same composition with the size after the crop.
        return AVVideoComposition(configuration: .init(colorPrimaries: composition.colorPrimaries, colorTransferFunction: composition.colorTransferFunction, colorYCbCrMatrix: composition.colorYCbCrMatrix,
                                                       customVideoCompositorClass: composition.customVideoCompositorClass, frameDuration: isTooFast ? shortest : composition.frameDuration, instructions: composition.instructions,
                                                       perFrameHDRDisplayMetadataPolicy: composition.perFrameHDRDisplayMetadataPolicy, renderSize: size,
                                                       sourceTrackIDForFrameTiming: isTooFast ? kCMPersistentTrackID_Invalid : composition.sourceTrackIDForFrameTiming))
    }

    /// 1000 nits compared with a paper white of 203 nits, the usual levels of HLG.
    static let hdrHeadroom: CGFloat = 1000.0 / 203

    /// One frame as a photo, for previews of looks and for Auto.
    public static func frame(_ source: VideoSource, at time: CMTime, longEdge: CGFloat) async throws -> BaseImage {
        let generator = AVAssetImageGenerator(asset: source.asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)
        generator.dynamicRangePolicy = .forceSDR
        let image = CIImage(cgImage: try await generator.image(at: time).image)
        return BaseImage(image: image, scale: image.extent.width / max(source.size.width, 1), fullSize: source.size, headroom: 1)
    }

    /// Writes a new HEVC file with sound. HDR stays HDR.
    public static func export(_ source: VideoSource, recipe: Recipe, to url: URL, longEdge: CGFloat? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let motion = recipe.motion ?? Motion(), range = timeRange(source, recipe: recipe), speed = motion.speed.isFinite ? min(max(motion.speed, 0.1), 8) : 1
        // The steps before the export take about half of the time.
        let share = speed < 1 ? 0.6 : motion.stabilization > 0 ? 0.3 : 0
        var path: CameraPath?
        if motion.stabilization > 0 { path = try await Stabilizer.analyze(source) { progress($0 * (speed < 1 ? 0.2 : 0.3)) } }
        let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var clip = source
        if speed != 1 { clip = try await VideoSource(asset: SlowMotion.asset(source, range: range, speed: speed, folder: folder, engine: .shared) { progress(0.2 + $0 * 0.4) }) }
        guard let session = AVAssetExportSession(asset: clip.asset, presetName: AVAssetExportPresetHEVCHighestQuality) else { throw VideoSource.Failure.noVideo }
        session.videoComposition = try await composition(clip, recipe: recipe, longEdge: longEdge, engine: .shared, start: speed == 1 ? 0 : range.start.seconds, speed: speed, path: path)
        session.timeRange = speed == 1 ? range : CMTimeRange(start: .zero, duration: clip.duration)
        session.audioTimePitchAlgorithm = .spectral
        session.metadata = try await source.asset.load(.metadata)
        nonisolated(unsafe) let watched = session
        let watcher = Task { for await state in watched.states(updateInterval: 0.2) { if case .exporting(let value) = state { progress(share + value.fractionCompleted * (1 - share)) } } }
        defer { watcher.cancel() }
        try? FileManager.default.removeItem(at: url)
        try await session.export(to: url, as: .mov)
    }

    // MARK: Better Video

    /// Looks at several moments, so the crop keeps the subject in all of them.
    public static func analyze(_ source: VideoSource, engine: RenderEngine = .shared) async -> BetterPhoto.Analysis? {
        var frames: [BaseImage] = []
        for part in [0.35, 0.05, 0.2, 0.5, 0.65, 0.8, 0.95] {
            if let image = try? await frame(source, at: CMTimeMultiplyByFloat64(source.duration, multiplier: part), longEdge: 1024) { frames.append(image) }
        }
        guard let first = frames.first else { return nil }
        let auto = await AutoAdjust.analyze(first, geometry: Geometry(), engine: engine)
        // A video is never turned by itself: the level changes while the camera moves.
        var level = Geometry()
        level.straighten = 1e-9
        var findings: [Composer.Finding] = []
        for image in frames { findings.append(await Composer.look(at: image, geometry: level, engine: engine)) }
        return BetterPhoto.Analysis(auto: auto, finding: Composer.combined(findings))
    }
}
