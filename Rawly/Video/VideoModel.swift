import AVFoundation
import Photos
import RawlyEngine
import SwiftUI

@Observable
final class VideoModel: Identifiable {
    enum Phase: Equatable { case loading, ready, failed }

    let item: EditorItem
    var id: String { item.id }
    let player = AVPlayer()
    private(set) var phase = Phase.loading
    private(set) var history = History(Recipe())
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var looks: [Look] = []
    private(set) var isAnalyzing = false
    private(set) var isFindingCrop = false
    /// Small frames for the trim strip.
    private(set) var strip: [CGImage] = []
    private(set) var format = CropFormat.keep
    private(set) var duration = 0.0
    /// 0...1 while the video is being written.
    private(set) var saveProgress: Double?
    var notice: LocalizedStringResource?
    var stabilizeProgress: Double?
    @ObservationIgnored var stabilizing: Task<Void, Never>?

    @ObservationIgnored private var original: VideoService.Original?
    @ObservationIgnored private(set) var source: VideoSource?
    @ObservationIgnored private var small: BaseImage?
    @ObservationIgnored private var found: (frame: BaseImage, analysis: AutoAdjust.Analysis)?
    /// The first look at the video is done, also when it found nothing.
    @ObservationIgnored private var isPrepared = false
    @ObservationIgnored private var better: BetterPhoto.Analysis?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var saved = Recipe()
    @ObservationIgnored private var updating: Task<Void, Never>?
    @ObservationIgnored private var needsUpdate = false
    @ObservationIgnored private var saving: Task<Bool, Never>?
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailBase: Recipe?
    @ObservationIgnored private var hasAccess = false

    var recipe: Recipe { history.current }
    var isAsset: Bool { if case .asset = item { true } else { false } }
    var hasChanges: Bool { recipe != saved }
    var isSaving: Bool { saveProgress != nil }
    /// Shown while a finger holds the video.
    var showsOriginal = false { didSet { if showsOriginal != oldValue { refresh(); applySpeed() } } }

    init(item: EditorItem) {
        self.item = item
        Task { await load() }
    }

    private func load() async {
        #if !os(macOS)
        // A video that was opened on purpose has sound, also with the silent switch on.
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        #endif
        do {
            switch item {
            case .asset(let asset):
                let result = try await VideoService.original(of: asset, progress: { _ in })
                original = result; source = result.source
                if let recipe = result.recipe { saved = recipe; history = History(recipe) }
                if result.isFromNewerVersion { notice = "This video was edited with a newer version of the app. You see the finished video." }
            case .file(let url):
                hasAccess = url.startAccessingSecurityScopedResource()
                source = try await VideoSource(asset: AVURLAsset(url: url))
            }
            guard let source else { throw PhotosError.notAvailable }
            let playerItem = AVPlayerItem(asset: source.asset)
            playerItem.videoComposition = try await VideoRenderer.composition(source, recipe: recipe, longEdge: Self.previewEdge)
            player.replaceCurrentItem(with: playerItem)
            duration = source.duration.seconds
            format = Self.format(of: recipe, size: source.size)
            watchEnd(of: playerItem)
            limitPlayback()
            applySpeed()
            phase = .ready
            if motion.stabilization > 0 { startStabilizing() }
            Task { await loadStrip() }
            found = await VideoService.analyze(source)
            isPrepared = true
            if let found { small = RenderEngine.shared.reduced(found.frame, longEdge: 260) }
            await prepareLooks()
        } catch { phase = .failed }
    }

    static let previewEdge: CGFloat = 1280

    func close() {
        stabilizing?.cancel()
        updating?.cancel(); thumbnailTask?.cancel(); saving?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player.pause()
        player.replaceCurrentItem(with: nil)
        if hasAccess, case .file(let url) = item { url.stopAccessingSecurityScopedResource(); hasAccess = false }
    }

    // MARK: Editing

    func apply(_ change: (inout Recipe) -> Void) {
        var next = recipe
        change(&next)
        history.set(next)
        refresh()
    }

    func undo() { history.undo(); didJump() }
    func redo() { history.redo(); didJump() }

    private func didJump() {
        applySpeed()
        if motion.stabilization > 0 { startStabilizing() }
        if let source { format = Self.format(of: recipe, size: source.size) }
        limitPlayback()
        refresh()
    }

    func value(_ adjustment: Adjustment) -> Binding<Double> {
        Binding { self.recipe[adjustment] } set: { value in self.change { $0[adjustment] = value } }
    }

    var strength: Binding<Double> {
        Binding { (self.recipe.look?.strength ?? 1) * 100 } set: { value in self.change { $0.setLookStrength(value / 100) } }
    }

    func change(_ edit: (inout Recipe) -> Void) {
        var next = recipe
        edit(&next)
        history.update(next)
        refresh()
    }

    func endChange() { history.commit() }

    func isActive(_ look: Look) -> Bool { recipe.look?.id == look.id }

    func applyLook(_ look: Look) {
        let next = isActive(look) ? recipe.withoutLook : look.apply(to: recipe)
        apply { $0 = next }
    }

    func auto() async {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }
        await prepared()
        guard let found else { return }
        let before = recipe
        let next = await Task.detached { AutoAdjust.apply(found.analysis, to: before, base: found.frame, engine: .shared) }.value
        if recipe == before { apply { $0 = next } }
    }

    private func prepareLooks() async {
        guard let found else { return }
        let before = recipe.withoutLook
        let (corrected, suited) = await Task.detached {
            let corrected = AutoAdjust.apply(found.analysis, to: before, base: found.frame, engine: .shared)
            return (corrected, AutoAdjust.looks(for: found.analysis, corrected: corrected, base: found.frame, engine: .shared))
        }.value
        looks = suited.map { Look(id: "look." + $0.id, preset: $0, corrected: corrected) }
    }

    /// The new composition also redraws a paused video. Only the latest change counts.
    func refresh() {
        needsUpdate = true
        guard updating == nil, let source, let item = player.currentItem else { return }
        updating = Task {
            // One at a time: while a slider moves, the video follows as fast as it can.
            while needsUpdate, !Task.isCancelled {
                needsUpdate = false
                if let next = try? await VideoRenderer.composition(source, recipe: showsOriginal ? Recipe() : recipe, longEdge: Self.previewEdge) { item.videoComposition = next }
                try? await Task.sleep(for: .milliseconds(30))
            }
            updating = nil
        }
    }

    func renderThumbnails(for wanted: [Look]) {
        guard let small else { return }
        let base = recipe.withoutLook
        if thumbnailBase != base { thumbnailBase = base; thumbnails = [:] }
        let missing = wanted.filter { thumbnails[$0.id] == nil }
        thumbnailTask?.cancel()
        thumbnailTask = Task {
            for look in missing {
                let recipe = look.apply(to: base)
                let image = await Task.detached(priority: .utility) { RenderEngine.shared.thumbnail(small, recipe: recipe) }.value
                guard !Task.isCancelled, thumbnailBase == base else { return }
                thumbnails[look.id] = image
            }
        }
    }

    // MARK: Better Video

    /// Somebody who taps early waits instead of getting nothing.
    private func prepared() async {
        while !isPrepared, phase == .ready, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func analysis() async -> BetterPhoto.Analysis? {
        if let better { return better }
        guard let source else { return nil }
        isFindingCrop = true
        defer { isFindingCrop = false }
        better = await Task.detached(priority: .userInitiated) { await VideoRenderer.analyze(source) }.value
        return better
    }

    /// Light, color, look and crop in one step.
    func betterVideo() async {
        guard let source, !isAnalyzing else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }
        await prepared()
        guard let found else { return }
        let before = recipe
        guard let analysis = await analysis() else { return }
        var options = BetterPhoto.Options()
        options.lightsSubject = false
        options.enhancesSky = false
        // A crop I made myself stays.
        if !before.geometry.isIdentity { options.format = .keep }
        let wanted = options
        let next = await Task.detached {
            let corrected = BetterPhoto.corrected(analysis, before, base: found.frame, engine: .shared)
            var wanted = wanted
            wanted.look = BetterPhoto.looks(for: analysis, corrected: corrected, base: found.frame, engine: .shared).first?.id
            return BetterPhoto.apply(wanted, analysis, corrected: corrected, to: before, source: source.size)
        }.value
        guard recipe == before else { return }
        apply { $0 = next }
        if wanted.format == .auto, !next.geometry.isIdentity { format = .auto }
    }

    // MARK: Crop

    private static func format(of recipe: Recipe, size: CGSize) -> CropFormat {
        guard !recipe.geometry.isIdentity else { return .keep }
        let crop = recipe.geometry.crop, shape = crop.width * size.width / max(crop.height * size.height, 1)
        return CropFormat.allCases.first { $0.ratio.map { abs($0 - shape) < 0.02 } ?? false } ?? .auto
    }

    func applyCrop(_ wanted: CropFormat) {
        format = wanted
        guard wanted != .keep else { apply { $0.geometry = Geometry() }; return }
        Task {
            guard let source, let analysis = await analysis(), format == wanted else { return }
            if let crop = Composer.crop(analysis.finding.subjects, frame: source.size, format: wanted) {
                apply { $0.geometry = Geometry(); $0.geometry.crop = crop }
            } else {
                format = .keep
                notice = "There is no room for a crop without cutting off somebody. Choose a format yourself."
            }
        }
    }

    /// Moves the crop in the direction that has room. 0...100
    var cropPosition: Binding<Double>? {
        let crop = recipe.geometry.crop, x = 1 - crop.width, y = 1 - crop.height
        guard max(x, y) > 0.01 else { return nil }
        let isTall = y >= x
        return Binding { (isTall ? self.recipe.geometry.crop.minY / y : self.recipe.geometry.crop.minX / x) * 100 } set: { value in
            self.change { if isTall { $0.geometry.crop.origin.y = value / 100 * y } else { $0.geometry.crop.origin.x = value / 100 * x } }
        }
    }

    // MARK: Trim

    var clip: ClipRange { recipe.clip ?? ClipRange(start: 0, end: duration) }

    /// Shows the frame at the handle while it moves.
    func moveClip(start: Double?, end: Double?) {
        var next = clip
        if let start { next.start = min(max(start, 0), next.end - min(0.5, duration)) }
        if let end { next.end = max(min(end, duration), next.start + min(0.5, duration)) }
        player.pause()
        var changed = recipe
        changed.clip = next.start <= 0.01 && next.end >= duration - 0.01 ? nil : next
        history.update(changed)
        limitPlayback(moves: false)
        player.seek(to: CMTime(seconds: start == nil ? next.end - 0.05 : next.start, preferredTimescale: 600), toleranceBefore: .init(value: 1, timescale: 30), toleranceAfter: .init(value: 1, timescale: 30))
    }

    func endClip() { history.commit(); limitPlayback() }

    /// Playback shows only the kept part.
    private func limitPlayback(moves: Bool = true) {
        guard let item = player.currentItem else { return }
        item.forwardPlaybackEndTime = recipe.clip.map { CMTime(seconds: $0.end, preferredTimescale: 600) } ?? .invalid
        let now = player.currentTime().seconds
        if moves, let clip = recipe.clip, now < clip.start - 0.05 || now >= clip.end - 0.06 { player.seek(to: CMTime(seconds: clip.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
    }

    /// Back to the start, so the next tap on Play works.
    private func watchEnd(of item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.player.seek(to: CMTime(seconds: self.clip.start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) } }
        }
    }

    private func loadStrip() async {
        guard let source else { return }
        for i in 0..<10 {
            guard let frame = try? await VideoRenderer.frame(source, at: CMTimeMultiplyByFloat64(source.duration, multiplier: (Double(i) + 0.5) / 10), longEdge: 160),
                  let image = await Task.detached(operation: { RenderEngine.shared.thumbnail(frame, recipe: Recipe()) }).value else { continue }
            strip.append(image)
        }
    }

    // MARK: Saving

    /// An asset is edited in place, a file becomes a new video in Photos.
    func save() async -> Bool {
        guard let source, !isSaving else { return false }
        guard hasChanges || !isAsset else { return true }
        player.pause()
        saveProgress = 0
        let recipe = recipe, original = original, item = item
        let progress: @Sendable (Double) -> Void = { value in Task { @MainActor in if self.saveProgress != nil { self.saveProgress = value } } }
        let task = Task { () -> Bool in
            do {
                if case .asset(let asset) = item, let original {
                    if recipe.isIdentity { try await PhotosService.revert(asset) } else {
                        try await PhotosService.commit([VideoService.render(recipe, original: original, asset: asset, progress: progress)])
                    }
                } else {
                    // The name is on the list of leftovers that are removed at the next start.
                    let url = FileManager.default.temporaryDirectory.appending(path: "export-" + UUID().uuidString + ".mov")
                    defer { try? FileManager.default.removeItem(at: url) }
                    try await VideoRenderer.export(source, recipe: recipe, to: url, progress: progress)
                    try await VideoService.addToLibrary(url)
                }
                return true
            } catch { return false }
        }
        saving = task
        let isDone = await task.value
        saveProgress = nil
        if isDone { saved = recipe } else if !task.isCancelled { notice = "The video could not be saved." }
        return isDone
    }

    func cancelSave() { saving?.cancel() }
}
