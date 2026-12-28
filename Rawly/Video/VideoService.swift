import AVFoundation
import Photos
import RawlyEngine

/// PhotoKit calls for videos. Like photos, Photos keeps the original and "Revert to Original" works everywhere.
nonisolated enum VideoService {
    struct Original: @unchecked Sendable {
        let source: VideoSource
        let input: PHContentEditingInput
        let recipe: Recipe?
        let isFromNewerVersion: Bool
    }

    static func original(of asset: PHAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> Original {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _ in progress(value) }
        options.canHandleAdjustmentData = { data in
            data.formatIdentifier == RecipeCoder.formatIdentifier && (try? RecipeCoder.decode(data.data)) != nil
        }
        /// Handed over once by Photos, then used by one task only.
        struct Box: @unchecked Sendable { let input: PHContentEditingInput }
        let input = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Box, any Error>) in
            asset.requestContentEditingInput(with: options) { @Sendable input, info in
                if let input { done.resume(returning: Box(input: input)) } else {
                    done.resume(throwing: (info[PHContentEditingInputErrorKey] as? any Error) ?? PhotosError.notAvailable)
                }
            }
        }.input
        guard let movie = input.audiovisualAsset else { throw PhotosError.notAvailable }
        var recipe: Recipe?, isNewer = false
        if let data = input.adjustmentData, data.formatIdentifier == RecipeCoder.formatIdentifier {
            do { recipe = try RecipeCoder.decode(data.data) } catch RecipeError.newerVersion { isNewer = true }
        }
        return Original(source: try await VideoSource(asset: movie), input: input, recipe: recipe, isFromNewerVersion: isNewer)
    }

    static func render(_ recipe: Recipe, original: Original, asset: PHAsset, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> PhotosService.Rendered {
        let data = try RecipeCoder.encode(recipe)
        guard data.count <= RecipeCoder.photosLimit else { throw PhotosError.recipeTooLarge }
        let output = PHContentEditingOutput(contentEditingInput: original.input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: RecipeCoder.formatIdentifier, formatVersion: String(Recipe.currentVersion), data: data)
        let url = try output.renderedContentURL(for: .quickTimeMovie)
        try await VideoRenderer.export(original.source, recipe: recipe, to: url, progress: progress)
        return PhotosService.Rendered(asset: asset, output: output)
    }

    /// Stores the edited copy of an opened file as a new video.
    static func addToLibrary(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    /// Auto for a video looks at one frame after the first third, where the scene has usually started.
    static func analyze(_ source: VideoSource) async -> (frame: BaseImage, analysis: AutoAdjust.Analysis)? {
        guard let frame = try? await VideoRenderer.frame(source, at: CMTimeMultiplyByFloat64(source.duration, multiplier: 0.35), longEdge: 1024) else { return nil }
        return (frame, await AutoAdjust.analyze(frame, geometry: Geometry(), engine: .shared))
    }
}
