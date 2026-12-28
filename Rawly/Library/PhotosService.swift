import CoreImage
@preconcurrency import Photos
import RawlyEngine
import UniformTypeIdentifiers

enum PhotosError: Error { case notAvailable, recipeTooLarge, missingPicture }

/// All PhotoKit calls that run off the main thread.
nonisolated enum PhotosService {
    struct Original: @unchecked Sendable {
        let url: URL
        let input: PHContentEditingInput
        let recipe: Recipe?
        /// The recipe was written by a newer version of the app.
        let isFromNewerVersion: Bool
    }

    /// Loads the untouched original and, if Rawly edited the photo before, its recipe.
    static func original(of asset: PHAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> Original {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { value, _ in progress(value) }
        // Photos returns the original only for edits the app understands. Otherwise it returns the edited photo.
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
        guard var url = input.fullSizeImageURL else { throw PhotosError.notAvailable }
        var recipe: Recipe?
        var isNewer = false
        if let data = input.adjustmentData, data.formatIdentifier == RecipeCoder.formatIdentifier {
            do { recipe = try RecipeCoder.decode(data.data) } catch RecipeError.newerVersion { isNewer = true }
        }
        if !asset.hasAdjustments || recipe != nil, let raw = try await rawResource(of: asset, current: url, progress: progress) { url = raw }
        return Original(url: url, input: input, recipe: recipe, isFromNewerVersion: isNewer)
    }

    private static var copiesFolder: URL { FileManager.default.temporaryDirectory.appending(path: "originals") }

    /// Deletes a RAW copy made by `rawResource`. Files that belong to Photos are never touched.
    static func removeCopy(_ url: URL) {
        if url.deletingLastPathComponent().standardizedFileURL == copiesFolder.standardizedFileURL { try? FileManager.default.removeItem(at: url) }
    }

    /// Copies and exports left over from the last run.
    static func removeLeftovers() {
        let temporary = FileManager.default.temporaryDirectory
        try? FileManager.default.removeItem(at: copiesFolder)
        for item in (try? FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? [] where item.lastPathComponent.hasPrefix("export-") {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Photos may hand out the processed picture of a RAW pair. Prefer the RAW file.
    private static func rawResource(of asset: PHAsset, current: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL? {
        let isRAW = { (id: String) in UTType(id)?.conforms(to: .rawImage) == true }
        if let type = try? current.resourceValues(forKeys: [.contentTypeKey]).contentType, type.conforms(to: .rawImage) { return nil }
        guard let resource = PHAssetResource.assetResources(for: asset).first(where: { [.photo, .alternatePhoto].contains($0.type) && isRAW($0.uniformTypeIdentifier) })
        else { return nil }
        let folder = copiesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString).appendingPathExtension(((resource.filename ?? "original.dng") as NSString).pathExtension)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { progress($0) }
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return url
    }

    /// A rendered edit that Photos has not stored yet.
    struct Rendered: @unchecked Sendable {
        let asset: PHAsset
        let output: PHContentEditingOutput
    }

    static func save(_ recipe: Recipe, source: PhotoSource, original: Original, asset: PHAsset, engine: RenderEngine) async throws {
        if recipe.cleaning > 0 { try? await Cleaner.prepare(source, options: recipe.raw, engine: engine) }
        try await commit([render(recipe, source: source, original: original, asset: asset, engine: engine)])
    }

    /// Stores edits in place. Photos keeps the originals, so "Revert to Original" works everywhere.
    /// iOS asks for permission once per call, so many photos go into one call.
    static func commit(_ edits: [Rendered]) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            for edit in edits { PHAssetChangeRequest(for: edit.asset).contentEditingOutput = edit.output }
        }
    }

    static func render(_ recipe: Recipe, source: PhotoSource, original: Original, asset: PHAsset, engine: RenderEngine) throws -> Rendered {
        let data = try RecipeCoder.encode(recipe)
        guard data.count <= RecipeCoder.photosLimit else { throw PhotosError.recipeTooLarge }
        // The finished photo would lose a layer on all devices.
        guard !recipe.missesPictures() else { throw PhotosError.missingPicture }
        let output = PHContentEditingOutput(contentEditingInput: original.input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: RecipeCoder.formatIdentifier, formatVersion: String(Recipe.currentVersion), data: data)
        var settings = ExportSettings()
        settings.quality = 0.95
        settings.hdr = true
        settings.includesLocation = true
        let url: URL
        if output.supportedRenderedContentTypes.contains(.heic) {
            url = try output.renderedContentURL(for: .heic)
        } else {
            settings.format = .jpeg
            url = output.renderedContentURL
        }
        try engine.export(source, recipe: recipe, settings: settings, keepsTransparency: false, to: url)
        return Rendered(asset: asset, output: output)
    }

    static func revert(_ asset: PHAsset) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            PHAssetChangeRequest(for: asset).revertAssetContentToOriginal()
        }
    }

    static func addToLibrary(_ url: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            _ = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
        }
    }
}
