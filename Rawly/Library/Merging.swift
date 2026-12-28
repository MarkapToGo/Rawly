import Photos
import RawlyEngine
import SwiftUI

/// Makes one new photo out of the selected ones. Nothing is stored before I say so.
@Observable
final class MergeModel: Identifiable {
    let kind: Merger.Kind
    private(set) var progress = 0.0
    private(set) var result: URL?
    private(set) var preview: CGImage?
    private(set) var failure: LocalizedStringResource?
    private(set) var isStored = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(_ kind: Merger.Kind, _ assets: [PHAsset]) {
        self.kind = kind
        // A panorama is joined in the order the photos were taken.
        let assets = assets.filter { $0.mediaType == .image }.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        start { asset in try await PhotosService.original(of: asset, progress: { _ in }).url } files: { load in
            var urls: [URL] = []
            for asset in assets.prefix(Merger.most) { urls.append(try await load(asset)) }
            return urls
        }
    }

    /// For tests with files.
    init(_ kind: Merger.Kind, files: [URL]) {
        self.kind = kind
        start { asset in throw PhotosError.notAvailable } files: { _ in files }
    }

    private func start(load: @escaping @MainActor (PHAsset) async throws -> URL, files: @escaping @MainActor (@MainActor (PHAsset) async throws -> URL) async throws -> [URL]) {
        let kind = kind
        task = Task {
            do {
                let urls = try await files(load)
                defer { for url in urls { PhotosService.removeCopy(url) } }
                let out = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString).heic")
                let work = Task.detached(priority: .userInitiated) { () -> CGImage? in
                    try Merger.merge(urls.map { try PhotoSource(url: $0) }, kind, engine: .shared, to: out) { value in Task { @MainActor in self.progress = value } }
                    guard let source = CGImageSourceCreateWithURL(out as CFURL, nil) else { return nil }
                    return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary)
                }
                preview = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                result = out
            } catch is CancellationError {
            } catch Merger.Failure.tooFew { failure = "Select at least two photos." } catch Merger.Failure.doNotMatch {
                if kind == .panorama { failure = "These photos do not fit together. Neighboring photos should overlap by about a third." }
                else { failure = "These photos do not show the same scene." }
            } catch { failure = "The photos could not be merged." }
        }
    }

    func store() async {
        guard let result, !isStored else { return }
        do { try await PhotosService.addToLibrary(result); isStored = true } catch { failure = "The photo could not be added to Photos." }
    }

    func close() {
        task?.cancel()
        if let result { try? FileManager.default.removeItem(at: result) }
    }
}

struct MergeView: View {
    let model: MergeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let failure = model.failure { ContentUnavailableView { Label(title: { Text(failure) }, icon: { Image(systemName: "exclamationmark.triangle") }) } }
                else if let preview = model.preview { Image(decorative: preview, scale: 1).resizable().scaledToFit().padding() }
                else { ProgressView(value: model.progress) { Text(model.kind == .panorama ? "Joining the panorama…" : "Merging the exposures…") }.frame(maxWidth: 280).padding() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(model.kind == .panorama ? Text("Panorama") : Text("Merged Exposures"))
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isStored { Label("Added to Photos.", systemImage: "checkmark") }
                    else { Button("Add to Photos") { Task { await model.store() } }.disabled(model.result == nil) }
                }
            }
        }
        #if os(macOS)
        .frame(width: 760, height: 520)
        #endif
        .onDisappear { model.close() }
    }
}
