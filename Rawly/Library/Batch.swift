import Photos
import RawlyEngine
import SwiftUI

/// Edits many photos one after another.
@Observable
final class BatchEditor {
    enum Action { case paste(Recipe), auto, better, preset(Preset) }

    private(set) var total = 0
    private(set) var done = 0
    private(set) var failures = 0
    private(set) var isRunning = false
    var result: LocalizedStringResource?
    @ObservationIgnored private var task: Task<Void, Never>?

    func run(_ action: Action, on assets: [PHAsset]) {
        guard !isRunning, !assets.isEmpty else { return }
        (total, done, failures, isRunning, result) = (assets.count, 0, 0, true, nil)
        task = Task {
            var saved = 0
            // Groups of 20: iOS asks once per group, and the rendered files do not fill the storage.
            for start in stride(from: 0, to: assets.count, by: 20) where !Task.isCancelled {
                var rendered: [PhotosService.Rendered] = []
                for asset in assets[start..<min(start + 20, assets.count)] where !Task.isCancelled {
                    if let edit = await Self.render(asset, action) { rendered.append(edit) } else { failures += 1 }
                    done += 1
                }
                guard !rendered.isEmpty, !Task.isCancelled else { continue }
                do { try await PhotosService.commit(rendered); saved += rendered.count } catch { failures += rendered.count }
            }
            isRunning = false
            if failures > 0 { result = "\(saved) photos edited, \(failures) could not be edited." }
            else if Task.isCancelled { result = "Stopped. \(saved) photos edited." }
            else { result = "\(saved) photos edited." }
        }
    }

    func cancel() { task?.cancel() }

    @concurrent private static func render(_ asset: PHAsset, _ action: Action) async -> PhotosService.Rendered? {
        if asset.mediaType == .video { return await renderVideo(asset, action) }
        guard let original = try? await PhotosService.original(of: asset, progress: { _ in }) else { return nil }
        defer { PhotosService.removeCopy(original.url) }
        guard !original.isFromNewerVersion, let source = try? PhotoSource(url: original.url) else { return nil }
        let engine = RenderEngine.shared
        var recipe = original.recipe ?? Recipe()
        if source.isRAW { recipe.raw.decoderVersion = await source.prepareDecoder(pinned: recipe.raw.decoderVersion) }
        switch action {
        case .paste(let copied): recipe.paste(copied, sections: RecipeSection.look)
        case .preset(let preset): recipe.apply(preset)
        case .better:
            guard let base = try? engine.decode(source, options: recipe.raw, longEdge: 1400) else { return nil }
            let analysis = await BetterPhoto.analyze(base, geometry: recipe.geometry, engine: engine)
            var options = BetterPhoto.Options()
            let corrected = BetterPhoto.corrected(analysis, recipe, base: base, engine: engine)
            options.look = BetterPhoto.looks(for: analysis, corrected: corrected, base: base, engine: engine).first?.id
            // A crop I made myself stays.
            if recipe.geometry.crop != CGRect(x: 0, y: 0, width: 1, height: 1) { options.format = .keep }
            recipe = BetterPhoto.apply(options, analysis, corrected: corrected, to: recipe, source: base.image.extent.size)
        case .auto:
            guard let base = try? engine.decode(source, options: recipe.raw, longEdge: 1024) else { return nil }
            recipe = AutoAdjust.apply(await AutoAdjust.analyze(base, geometry: recipe.geometry, engine: engine), to: recipe, base: base, engine: engine)
        }
        if recipe.cleaning > 0 { try? await Cleaner.prepare(source, options: recipe.raw, engine: engine) }
        return try? PhotosService.render(recipe, source: source, original: original, asset: asset, engine: engine)
    }

    @concurrent private static func renderVideo(_ asset: PHAsset, _ action: Action) async -> PhotosService.Rendered? {
        guard let original = try? await VideoService.original(of: asset, progress: { _ in }), !original.isFromNewerVersion else { return nil }
        var recipe = original.recipe ?? Recipe()
        switch action {
        case .paste(let copied): recipe.paste(copied, sections: RecipeSection.look)
        case .preset(let preset): recipe.apply(preset)
        case .better:
            guard let analysis = await VideoRenderer.analyze(original.source), let found = await VideoService.analyze(original.source) else { return nil }
            var options = BetterPhoto.Options()
            let corrected = BetterPhoto.corrected(analysis, recipe, base: found.frame, engine: .shared)
            options.look = BetterPhoto.looks(for: analysis, corrected: corrected, base: found.frame, engine: .shared).first?.id
            options.lightsSubject = false
            options.enhancesSky = false
            if !recipe.geometry.isIdentity { options.format = .keep }
            recipe = BetterPhoto.apply(options, analysis, corrected: corrected, to: recipe, source: original.source.size)
        case .auto:
            guard let found = await VideoService.analyze(original.source) else { return nil }
            recipe = AutoAdjust.apply(found.analysis, to: recipe, base: found.frame, engine: .shared)
        }
        return try? await VideoService.render(recipe, original: original, asset: asset)
    }

    /// Reads the edit of a photo for pasting it elsewhere.
    static func copyEdits(from asset: PHAsset) async -> Bool {
        if asset.mediaType == .video {
            guard let recipe = try? await VideoService.original(of: asset, progress: { _ in }).recipe else { return false }
            EditClipboard.shared.recipe = recipe
            return true
        }
        guard let original = try? await PhotosService.original(of: asset, progress: { _ in }) else { return false }
        PhotosService.removeCopy(original.url)
        guard let recipe = original.recipe else { return false }
        EditClipboard.shared.recipe = recipe
        return true
    }
}

/// Actions for the selected photos.
struct BatchBar: View {
    let batch: BatchEditor
    let assets: () -> [PHAsset]
    let count: Int
    @State private var merge: MergeModel?

    var body: some View {
        VStack(spacing: 10) {
            if !batch.isRunning { Text("\(count) photos selected").font(.footnote).foregroundStyle(.secondary) }
            actions
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
        .padding()
        .sheet(item: $merge) { MergeView(model: $0) }
    }

    private var actions: some View {
        HStack(spacing: 20) {
            if batch.isRunning {
                ProgressView(value: Double(batch.done), total: Double(max(batch.total, 1))) { Text("Editing \(batch.done) of \(batch.total)").font(.footnote).monospacedDigit() }
                    .frame(maxWidth: 260)
                Button("Stop", systemImage: "xmark") { batch.cancel() }
            } else {
                Menu("Auto", systemImage: "wand.and.sparkles") {
                    Button("Better Photo (Beta)", systemImage: "sparkles") { batch.run(.better, on: assets()) }
                    Button("Auto", systemImage: "wand.and.sparkles") { batch.run(.auto, on: assets()) }
                }
                .menuIndicator(.hidden)
                Menu("Presets", systemImage: "camera.filters") {
                    if !PresetLibrary.shared.own.isEmpty { Menu("My Presets") { items(PresetLibrary.shared.own) } }
                    ForEach(Preset.Group.allCases) { group in Menu { items(Preset.builtIn.filter { $0.group == group }) } label: { Text(PresetShelf.group(group).title) } }
                }
                .menuIndicator(.hidden)
                Button("Paste", systemImage: "doc.on.clipboard") { if let recipe = EditClipboard.shared.recipe { batch.run(.paste(recipe), on: assets()) } }
                    .disabled(EditClipboard.shared.recipe == nil)
                Menu("Merge", systemImage: "square.stack.3d.down.right") {
                    Button("Merge Exposures", systemImage: "circle.lefthalf.filled") { merge = MergeModel(.exposures, assets()) }
                    Button("Panorama", systemImage: "pano") { merge = MergeModel(.panorama, assets()) }
                }
                .menuIndicator(.hidden).labelStyle(.iconOnly)
                .disabled(count < 2 || count > Merger.most)
            }
        }
        .labelStyle(.titleAndIcon)
        .font(.callout)
        .lineLimit(1)
        .buttonStyle(.plain)
        .disabled(count == 0 && !batch.isRunning)
    }

    private func items(_ presets: [Preset]) -> some View {
        ForEach(presets) { preset in Button { batch.run(.preset(preset), on: assets()) } label: { Text(verbatim: preset.title) } }
    }
}
