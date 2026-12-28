import PhotosUI
import RawlyEngine
import SwiftUI

/// A picked photo as a file in the temporary folder. It is only read for its colors and deleted right afterwards.
struct PickedPhoto: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(received.file.pathExtension)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedPhoto(url: copy)
        }
    }
}

extension EditorModel {
    /// Matches light and colors of this photo to another one. The result is stored with my presets, so it fits more photos.
    func copyLook(from item: PhotosPickerItem) async -> Bool {
        guard let picked = try? await item.loadTransferable(type: PickedPhoto.self) else { notice = "The photo could not be read."; return false }
        defer { try? FileManager.default.removeItem(at: picked.url) }
        return await copyLook(from: picked.url)
    }

    func copyLook(from url: URL) async -> Bool {
        guard !isAnalyzing, phase == .ready, let preview = previewBase else { return false }
        isAnalyzing = true
        defer { isAnalyzing = false }
        let engine = RenderEngine.shared, before = recipe, start = recipe.withoutLook
        let number = PresetLibrary.shared.own.count { $0.id.hasPrefix("copied-") } + 1, name = String(localized: "Copied Look \(number)")
        let preset = await Task.detached(priority: .userInitiated) { () -> Preset? in
            guard let source = try? PhotoSource(url: url), let reference = try? engine.decode(source, options: RawOptions(), longEdge: 800) else { return nil }
            var preset = LookMatcher.match(reference, onto: engine.reduced(preview, longEdge: 800) ?? preview, recipe: start, name: name, engine: engine)
            preset.id = "copied-" + UUID().uuidString
            return preset
        }.value
        guard let preset else { notice = "The photo could not be read."; return false }
        guard recipe == before else { return false }
        PresetLibrary.shared.edit { try $0.save(preset) }
        apply { $0 = Look(id: preset.id, preset: preset).apply(to: $0.withoutLook) }
        return true
    }
}
