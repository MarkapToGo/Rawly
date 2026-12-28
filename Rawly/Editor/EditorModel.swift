import CoreImage
import ImageIO
import Photos
import RawlyEngine
import SwiftUI

enum EditorItem: Equatable, Identifiable {
    case asset(PHAsset)
    case file(URL)

    var id: String {
        switch self { case .asset(let asset): asset.localIdentifier; case .file(let url): url.absoluteString }
    }
}

enum EditorTool: String, CaseIterable, Identifiable {
    case presets, light, color, detail, effects, masks, retouch, layers, crop
    var id: String { rawValue }
    var group: Adjustment.Group? { Adjustment.Group(rawValue: rawValue) }
}

@Observable
final class EditorModel {
    enum Phase: Equatable { case loading, ready, failed }

    let item: EditorItem
    private(set) var phase = Phase.loading
    private(set) var downloadProgress: Double?
    private(set) var placeholder: CGImage?
    private(set) var isSaving = false
    var notice: LocalizedStringResource?

    private(set) var history = History(Recipe())
    private(set) var savedRecipe = Recipe()
    var recipe: Recipe { history.current }
    var hasUnsavedChanges: Bool { recipe != savedRecipe }

    var tool = EditorTool.light { didSet { if tool != oldValue { zoom = 1; offset = .zero; isPickingWhite = false; isPickingRange = false; masking.pick = nil; masking.showsOverlay = false; retouching.spot = nil; retouching.stroke = nil; } } }
    var retouching = RetouchSession()
    var masking = MaskSession()
    /// The photo without edits except retouching, reduced.
    var previewBase: BaseImage? { base(with: recipe.retouch) }
    func base(with spots: [RetouchSpot]) -> BaseImage? { preview.map { Retoucher.apply(spots, to: $0) } }
    /// 0...1 while the noise is being removed.
    var cleaningProgress: Double?
    /// Identifier of the layer that shows its frame.
    var selectedLayer: String?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var pausedChange: String?
    var isFindingSubject = false
    var isPickingWhite = false
    /// The next tap on the photo chooses a range of the color mixer.
    var isPickingRange = false
    var mixerRange = ColorRange.red
    var showsOriginal = false
    /// Before on the left, after on the right.
    var showsSplit = false
    /// 0 is the left edge of the visible photo, 1 the right edge.
    var splitPosition: CGFloat = 0.5
    var isSplit: Bool { showsSplit && tool != .crop && !showsOriginal && phase == .ready }
    var showsHistory = false
    private(set) var versions: [EditVersion] = []
    private(set) var versionThumbnails: [String: CGImage] = [:]
    var showsClipping = false
    var showsHDR = true
    var showsHistogram = false { didSet { updateHistogram() } }
    private(set) var isInteracting = false
    private(set) var histogram: [SIMD3<Float>] = []

    /// 1 fits the photo into the canvas.
    var zoom: CGFloat = 1
    var offset = CGSize.zero

    private(set) var source: PhotoSource?
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var looks: [Look] = []
    var isAnalyzing = false
    @ObservationIgnored private var thumbnailBase: Recipe?
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var analysis: AutoAdjust.Analysis?
    private var preview: BaseImage?
    private var full: BaseImage?
    @ObservationIgnored private var original: PhotosService.Original?
    @ObservationIgnored private var isLoadingFull = false
    @ObservationIgnored private var histogramTask: Task<Void, Never>?
    @ObservationIgnored private var scopedURL: URL?
    @ObservationIgnored private var draftID: String?
    @ObservationIgnored private let engine = RenderEngine.shared
    @ObservationIgnored private static let drafts = try? DraftStore(folder: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.rawly.editor").appending(path: "Drafts"))
    @ObservationIgnored private static let versionStore = try? VersionStore(folder: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.rawly.editor").appending(path: "Versions"))
    private static let previewEdge: CGFloat = 2200
    /// Pixels on the screen per pixel of the preview.
    @ObservationIgnored private var screenScale: CGFloat = 1
    @ObservationIgnored private var moving: (photo: CIImage, edge: CGFloat, retouch: [RetouchSpot], base: BaseImage)?

    init(item: EditorItem) { self.item = item }

    var hasHDR: Bool { (preview?.headroom ?? 1) > 1.01 }
    var isAsset: Bool { if case .asset = item { true } else { false } }

    // MARK: Opening

    func open() async {
        guard phase == .loading, source == nil else { return }
        let start = ContinuousClock.now
        do {
            var stored: Recipe?
            var draft: Recipe?
            let url: URL
            switch item {
            case .asset(let asset):
                let result = try await PhotosService.original(of: asset) { value in
                    Task { @MainActor in self.downloadProgress = value < 1 ? value : nil }
                }
                original = result
                url = result.url
                stored = result.recipe
                if result.isFromNewerVersion { notice = "This photo was edited with a newer version of the app. You are editing the finished picture." }
                draftID = "asset-" + asset.localIdentifier
                draft = loadDraft(newerThan: asset.adjustmentTimestamp)
            case .file(let file):
                if file.startAccessingSecurityScopedResource() { scopedURL = file }
                url = file
                draftID = try await Task.detached { try DraftStore.contentID(of: file) }.value
                stored = loadDraft(newerThan: nil)
            }
            downloadProgress = nil
            placeholder = await Task.detached { Self.embeddedPreview(url) }.value

            let source = try await Task.detached { try PhotoSource(url: url) }.value
            var recipe = draft ?? stored ?? Recipe()
            if source.isRAW { recipe.raw.decoderVersion = await source.prepareDecoder(pinned: recipe.raw.decoderVersion) }
            history = History(recipe)
            savedRecipe = recipe
            if draft != nil { savedRecipe = stored ?? Recipe(); savedRecipe.raw.decoderVersion = recipe.raw.decoderVersion }
            preview = try await decode(source, recipe.raw, longEdge: Self.previewEdge)
            self.source = source
            phase = .ready
            if recipe.missesPictures() { notice = Self.missingPicture }
            resumeCleaning()
            loadVersions()
            placeholder = nil
            Measurements.shared.open = start.duration(to: .now)
            updateHistogram()
        } catch {
            phase = .failed
        }
    }

    func close() {
        endPausedChange()
        histogramTask?.cancel()
        thumbnailTask?.cancel()
        saveDraft()
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        if let original { PhotosService.removeCopy(original.url) }
        full = nil
        engine.clearCaches()
    }

    private nonisolated static func embeddedPreview(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false, kCGImageSourceThumbnailMaxPixelSize: 1600, kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    }

    func decode(_ source: PhotoSource, _ options: RawOptions, longEdge: CGFloat?) async throws -> BaseImage {
        let engine = engine
        return try await Task.detached(priority: .userInitiated) { try engine.decode(source, options: options, longEdge: longEdge) }.value
    }

    /// Reads the photo again, for example because its clean copy is ready now.
    func reloadPreview() async {
        guard let source else { return }
        let options = recipe.raw
        guard let base = try? await decode(source, options, longEdge: Self.previewEdge), recipe.raw == options else { return }
        preview = base
        full = nil
        updateHistogram()
    }

    // MARK: Editing

    func value(_ adjustment: Adjustment) -> Binding<Double> {
        Binding { self.recipe[adjustment] } set: { value in self.change { $0[adjustment] = value } }
    }

    /// Part of a running gesture. `endChange()` turns it into one undo step.
    func change(_ edit: (inout Recipe) -> Void) {
        endPausedChange()
        var next = recipe
        edit(&next)
        guard next != recipe else { return }
        isInteracting = true
        history.update(next)
        updateHistogram()
    }

    func endChange() {
        pause?.cancel()
        pause = nil
        isInteracting = false
        history.commit()
        didEdit()
    }

    /// For typing and the color picker, which never say when they are done: the change ends after a short pause,
    /// or at once when something else changes. `name` tells which changes belong together.
    func changeWithPause(_ name: String, _ edit: () -> Void) {
        if pausedChange != name { endPausedChange() }
        pause?.cancel()
        pause = nil
        edit()
        pausedChange = name
        pause = Task {
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { endChange() }
        }
    }

    func endPausedChange() { if pause != nil { endChange() } }

    /// A complete step such as a button press.
    func apply(_ label: String? = nil, _ edit: (inout Recipe) -> Void) {
        var next = recipe
        edit(&next)
        history.set(next, label: label)
        didEdit()
    }

    func undo() { let raw = recipe.raw; history.undo(); didEdit(); reloadIfNeeded(raw) }
    func redo() { let raw = recipe.raw; history.redo(); didEdit(); reloadIfNeeded(raw) }

    func jump(to step: Int) { let raw = recipe.raw; history.jump(to: step); didEdit(); reloadIfNeeded(raw) }

    func paste(_ copied: Recipe, sections: Set<RecipeSection> = RecipeSection.look) {
        apply(StepLabel.paste.rawValue) { $0.paste(copied, sections: sections) }
    }

    // MARK: Versions

    private func loadVersions() {
        guard let draftID, let store = Self.versionStore else { return }
        do { versions = try store.versions(of: draftID) } catch { notice = "The versions of this photo could not be read." }
    }

    private func editVersions(_ edit: (VersionStore, String) throws -> Void) {
        guard let draftID, let store = Self.versionStore else { notice = "The version could not be stored on this device."; return }
        do { try edit(store, draftID); versions = try store.versions(of: draftID) } catch { notice = "The version could not be stored on this device." }
    }

    func saveVersion(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = EditVersion(name: name.isEmpty ? String(localized: "Version \(versions.count + 1)") : name, recipe: recipe)
        editVersions { try $0.add(version, to: $1) }
    }

    func renameVersion(_ version: EditVersion, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { editVersions { try $0.rename(version.id, to: name, of: $1) } }
    }

    func removeVersion(_ version: EditVersion) { editVersions { try $0.remove(version.id, of: $1) } }

    /// One step in the history, so it can be undone.
    func applyVersion(_ version: EditVersion) {
        let raw = recipe.raw
        apply(StepLabel.version + version.name) { $0 = version.recipe }
        reloadIfNeeded(raw)
    }

    func renderVersionThumbnails() async {
        guard let preview else { return }
        let engine = engine
        guard let small = await Task.detached(operation: { engine.reduced(preview, longEdge: 200) }).value else { return }
        for version in versions where versionThumbnails[version.id] == nil {
            let recipe = version.recipe
            versionThumbnails[version.id] = await Task.detached(priority: .utility) { engine.thumbnail(small, recipe: recipe) }.value
        }
    }

    func setLensCorrection(_ isOn: Bool) {
        let raw = recipe.raw
        apply { $0.raw.lensCorrection = isOn }
        reloadIfNeeded(raw)
    }

    private func didEdit() {
        saveDraft()
        updateHistogram()
    }

    /// Decoder settings need a new decode. All other changes work on the photo in memory.
    private func reloadIfNeeded(_ old: RawOptions) {
        guard old != recipe.raw, let source else { return }
        let wanted = recipe.raw
        full = nil
        Task {
            guard let base = try? await decode(source, wanted, longEdge: Self.previewEdge), recipe.raw == wanted else { return }
            preview = base
            updateHistogram()
        }
    }

    /// `point` is in the pixels of the finished photo, origin at the bottom left, from 0 to 1.
    func pickWhite(at point: CGPoint) {
        guard let preview else { return }
        let plan = GeometryPlan(recipe.geometry, source: preview.image.extent.size)
        let source = plan.sourcePoint(forResult: CGPoint(x: point.x * plan.crop.width, y: point.y * plan.crop.height))
        guard let result = WhiteBalance.neutralizing(engine.averageColor(preview, at: source)) else {
            notice = "This spot is too dark. Choose a light gray area."
            return
        }
        apply { $0[.temperature] = result.temperature; $0[.tint] = result.tint }
        isPickingWhite = false
    }

    func pickRange(at point: CGPoint) {
        guard let image = displayImage else { return }
        let pixel = engine.pixel(image, at: CGPoint(x: point.x * image.extent.width, y: point.y * image.extent.height))
        guard let range = ColorRange.nearest(to: SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))) else {
            notice = "This spot has no color. Choose a colorful area."
            return
        }
        mixerRange = range
        isPickingRange = false
    }

    // MARK: Auto and presets

    var strength: Binding<Double> {
        Binding { (self.recipe.look?.strength ?? 1) * 100 } set: { value in self.change { $0.setLookStrength(value / 100) } }
    }

    /// A second tap takes the preset away again.
    func applyLook(_ look: Look) {
        let next = isActive(look) ? recipe.withoutLook : look.apply(to: recipe)
        apply { $0 = next }
    }

    func isActive(_ look: Look) -> Bool { recipe.look?.id == look.id }

    private func analyze() async -> AutoAdjust.Analysis? {
        if let analysis { return analysis }
        guard let preview else { return nil }
        let engine = engine, geometry = recipe.geometry
        analysis = await Task.detached { await AutoAdjust.analyze(preview, geometry: geometry, engine: engine) }.value
        return analysis
    }

    /// Moves the normal sliders. `nil` means light and color.
    func auto(_ groups: Set<Adjustment.Group> = [.light, .color, .detail]) async {
        guard !isAnalyzing, phase == .ready else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }
        guard let result = await analyze(), let preview else { return }
        let engine = engine, before = recipe
        let next = await Task.detached { AutoAdjust.apply(result, to: before, groups: groups, base: preview, engine: engine) }.value
        if recipe == before { apply(StepLabel.auto.rawValue) { $0 = next } }
    }

    /// Prepares the finished versions that suit this photo.
    func prepareLooks() async {
        guard looks.isEmpty, phase == .ready, let result = await analyze(), let preview else { return }
        let engine = engine, before = recipe.withoutLook
        let (corrected, found) = await Task.detached {
            let corrected = AutoAdjust.apply(result, to: before, base: preview, engine: engine)
            return (corrected, AutoAdjust.looks(for: result, corrected: corrected, base: preview, engine: engine))
        }.value
        looks = found.map { Look(id: "look." + $0.id, preset: $0, corrected: corrected) }
    }

    /// Small versions of this photo with every look, made in the background.
    func renderThumbnails(for wanted: [Look]) {
        guard let preview, phase == .ready else { return }
        let base = recipe.withoutLook
        if thumbnailBase != base { thumbnailBase = base; thumbnails = [:] }
        let missing = wanted.filter { thumbnails[$0.id] == nil }
        thumbnailTask?.cancel()
        guard !missing.isEmpty else { return }
        let engine = engine
        thumbnailTask = Task {
            let small = await Task.detached { engine.reduced(preview, longEdge: 260) }.value
            guard let small else { return }
            for look in missing {
                let recipe = look.apply(to: base)
                let image = await Task.detached(priority: .utility) { engine.thumbnail(small, recipe: recipe) }.value
                guard !Task.isCancelled, thumbnailBase == base else { return }
                thumbnails[look.id] = image
            }
        }
    }

    /// Makes the walls of a building parallel and upright. Without a building, levels the horizon.
    func straightenAutomatically() async {
        guard let preview else { return }
        let geometry = recipe.geometry, engine = engine
        let (upright, angle) = await Task.detached {
            let upright = UprightDetector.find(preview, geometry: geometry, engine: engine)
            return (upright, upright == nil ? await HorizonDetector.straightenAngle(preview, geometry: geometry, engine: engine) : nil)
        }.value
        if let upright { apply { $0.geometry.perspectiveVertical = upright.vertical; $0.geometry.straighten = upright.straighten } }
        else if let angle { apply { $0.geometry.straighten = angle } }
        else { notice = "No crooked lines found." }
    }

    // MARK: Showing

    var displayImage: CIImage? {
        guard let (base, isRetouched) = shownBase else { return nil }
        var shown = showsOriginal ? unedited : recipe
        if isRetouched { shown.retouch = [] }
        let image = Pipeline.render(base, shown, .init(hdr: showsHDR && hasHDR, showsFullFrame: tool == .crop, showsClipping: showsClipping && !showsOriginal,
                                                       overlay: masking.showsOverlay ? selectedMask?.id : nil))
        return shown.background?.style == .transparent ? Self.overSquares(image) : image
    }

    /// While a slider moves on the fitted photo, only the pixels that fit on the screen are computed. That keeps masks at 60 frames per second.
    private var shownBase: (base: BaseImage, isRetouched: Bool)? {
        guard let preview else { return nil }
        guard isInteracting, zoom <= 1 else { return (full ?? preview, false) }
        let isHeavy = !recipe.masks.isEmpty || recipe.portrait != nil || recipe.background != nil || recipe.sky != nil
        // Slightly softer, only until the finger lifts.
        let factor = screenScale * (isHeavy ? 0.8 : 1)
        guard factor < 0.85, !showsOriginal else { return (preview, false) }
        // Steps, so small layout changes do not make a new copy.
        let long = max(preview.image.extent.width, preview.image.extent.height), edge = max((long * factor / 64).rounded(.up) * 64, 480)
        if let known = moving, known.photo === preview.image, known.edge == edge, known.retouch == recipe.retouch { return (known.base, true) }
        guard let source = previewBase, let base = engine.reduced(source, longEdge: edge) else { return (preview, false) }
        moving = (preview.image, edge, recipe.retouch, base)
        return (base, true)
    }

    /// The same crop without any other edit.
    private var unedited: Recipe {
        var result = Recipe()
        result.geometry = recipe.geometry
        return result
    }

    /// The left side of the split view.
    var beforeImage: CIImage? {
        guard isSplit, let base = shownBase?.base else { return nil }
        return Pipeline.render(base, unedited, .init(hdr: showsHDR && hasHDR))
    }

    /// Pixels of the finished photo in full size.
    var resultSize: CGSize { preview.map { GeometryPlan(recipe.geometry, source: $0.fullSize).crop.size } ?? .zero }

    /// Size of what the canvas shows, only the proportions matter.
    var displaySize: CGSize {
        guard let preview else { return .zero }
        let plan = GeometryPlan(recipe.geometry, source: preview.image.extent.size)
        return tool == .crop ? plan.frame : plan.crop.size
    }

    /// Called by the canvas with the magnification of the preview in screen pixels.
    func needsPixels(_ magnification: CGFloat) {
        if let preview { screenScale = magnification * (full ?? preview).image.extent.width / preview.image.extent.width }
        guard magnification > 1.15, full == nil, !isLoadingFull, let source, let preview, preview.scale < 1 else { return }
        isLoadingFull = true
        let options = recipe.raw
        Task {
            let base = try? await decode(source, options, longEdge: nil)
            if recipe.raw == options { full = base }
            isLoadingFull = false
        }
    }

    func releaseMemory() {
        full = nil
        engine.clearCaches()
    }

    private func updateHistogram() {
        guard showsHistogram, let preview, histogramTask == nil else { return }
        let engine = engine
        histogramTask = Task {
            let recipe = recipe
            let bins = await Task.detached(priority: .utility) { engine.histogram(Pipeline.render(preview, recipe)) }.value
            histogram = bins
            histogramTask = nil
            if recipe != self.recipe { updateHistogram() }
        }
    }

    // MARK: Saving

    private func loadDraft(newerThan date: Date?) -> Recipe? {
        guard let draftID, let recipe = try? Self.drafts?.load(draftID) else { return nil }
        if let date, let modified = Self.drafts?.modified(draftID), modified < date { return nil }
        return recipe
    }

    private func saveDraft() {
        guard let draftID, phase == .ready else { return }
        if isAsset && !hasUnsavedChanges || recipe.isIdentity {
            try? Self.drafts?.remove(draftID)
        } else {
            do { try Self.drafts?.save(recipe, for: draftID) } catch { notice = "The edit could not be stored on this device." }
        }
    }

    /// Writes the edit into the Photos library. Files keep their edits in the app.
    func save() async -> Bool {
        guard case .asset(let asset) = item, let original, let source, hasUnsavedChanges else { return true }
        guard !recipe.missesPictures() else { notice = Self.missingPicture; return false }
        isSaving = true
        defer { isSaving = false }
        let recipe = recipe, engine = engine
        do {
            if recipe.isIdentity {
                try await PhotosService.revert(asset)
            } else {
                let start = ContinuousClock.now
                try await Task.detached(priority: .userInitiated) {
                    try await PhotosService.save(recipe, source: source, original: original, asset: asset, engine: engine)
                }.value
                Measurements.shared.export = start.duration(to: .now)
            }
            savedRecipe = recipe
            saveDraft()
            return true
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return false
        } catch {
            notice = "The photo could not be saved. Your edit is kept on this device."
            return false
        }
    }

    static let missingPicture: LocalizedStringResource = "A picture used in this edit is only on the device where you added it. To save or export here, delete or hide its layer, or choose another sky."

    func revert() {
        let raw = recipe.raw
        apply(StepLabel.reset.rawValue) { recipe in
            let decoder = recipe.raw.decoderVersion
            recipe = Recipe()
            recipe.raw.decoderVersion = decoder
        }
        reloadIfNeeded(raw)
    }

    func discardChanges() {
        history = History(savedRecipe)
        saveDraft()
    }

    /// Renders a new file into the temporary folder.
    func export(_ settings: ExportSettings, enlarge: Int? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL {
        guard let source else { throw PhotosError.notAvailable }
        guard !recipe.missesPictures() else { throw PhotosError.missingPicture }
        let recipe = recipe, engine = engine, name = exportName
        let start = ContinuousClock.now
        let url = try await Task.detached(priority: .userInitiated) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if recipe.cleaning > 0 { try? await Cleaner.prepare(source, options: recipe.raw, engine: engine) }
            let url = folder.appending(path: name).appendingPathExtension(settings.format.type.preferredFilenameExtension ?? settings.format.rawValue)
            if let enlarge { try await engine.exportEnlarged(source, recipe: recipe, settings: settings, factor: enlarge, to: url, progress: progress) }
            else { try engine.export(source, recipe: recipe, settings: settings, to: url) }
            return url
        }.value
        Measurements.shared.export = start.duration(to: .now)
        return url
    }

    private var exportName: String {
        switch item {
        case .file(let url): url.deletingPathExtension().lastPathComponent
        case .asset(let asset):
            PHAssetResource.assetResources(for: asset).lazy.compactMap(\.filename).first.map { ($0 as NSString).deletingPathExtension } ?? "Photo"
        }
    }
}

/// Real timings, shown in Settings so they can be checked on every device.
@Observable
final class Measurements {
    static let shared = Measurements()
    var open: Duration?
    var export: Duration?
}
