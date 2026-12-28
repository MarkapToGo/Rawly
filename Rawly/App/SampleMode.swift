#if DEBUG
import Foundation
import Photos
import RawlyEngine

/// Debug builds only. Launch arguments for screenshots and tests:
/// `-openFile <path>`, `-tool <name>`, `-page <name>`, `-recipeFile <path>`, `-auto YES`, `-look <preset id>`, `-select YES`, `-split YES`, `-zoom <factor>`,
/// `-mask <kinds>`, `-maskExposure <value>`, `-photosTest <photo path>` and `-batchTest <photo path>`.
enum SampleMode {
    private(set) static var file: URL?
    private(set) static var tool: EditorTool?
    /// `-sheet export`, `-sheet settings` or `-sheet history`
    static var sheet: String? { UserDefaults.standard.string(forKey: "sheet") }
    static var recipe: Recipe? { UserDefaults.standard.string(forKey: "recipeFile").flatMap { try? RecipeCoder.decode(Data(contentsOf: URL(filePath: $0))) } }

    static var page: ToolPage { UserDefaults.standard.string(forKey: "page").flatMap(ToolPage.init) ?? .sliders }

    /// `-videoTest <path>`: adds a video to the library, edits it, reads it back and reverts it. Only for a simulator.
    static func runVideoTestIfAsked() {
        guard let path = UserDefaults.standard.string(forKey: "videoTest") else { return }
        Task {
            var lines: [String] = []
            func note(_ text: String) { lines.append(text); try? lines.joined(separator: "\n").write(to: URL.cachesDirectory.appending(path: "video-test.txt"), atomically: true, encoding: .utf8) }
            do {
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
                try await VideoService.addToLibrary(URL(filePath: path))
                func newest() -> PHAsset {
                    let options = PHFetchOptions(); options.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: false)]
                    return PHAsset.fetchAssets(with: .video, options: options).firstObject!
                }
                let model = VideoModel(item: .asset(newest()))
                while model.phase == .loading { try await Task.sleep(for: .milliseconds(50)) }
                note("opened \(model.phase) recipe empty=\(model.recipe.isIdentity)")
                model.applyLook(Look(id: "night.city-lights", preset: Preset.builtIn.first { $0.id == "night.city-lights" }!))
                model.applyCrop(.scope)
                while model.recipe.geometry.isIdentity { try await Task.sleep(for: .milliseconds(50)) }
                model.moveClip(start: 1, end: nil); model.moveClip(start: nil, end: 3); model.endClip()
                let start = ContinuousClock.now
                note("saved \(await model.save()) in \(ContinuousClock.now - start) for \(newest().duration) s, adjusted=\(newest().hasAdjustments)")
                let wanted = model.recipe
                model.close()
                let again = try await VideoService.original(of: newest(), progress: { _ in })
                note("reopened same recipe=\(again.recipe == wanted) size=\(again.source.size) hdr=\(again.source.isHDR)")
                let finished = try await withCheckedThrowingContinuation { (done: CheckedContinuation<VideoSource, any Error>) in
                    PHImageManager.default().requestAVAsset(forVideo: newest(), options: nil) { @Sendable asset, _, _ in
                        nonisolated(unsafe) let asset = asset
                        Task { do { done.resume(returning: try await VideoSource(asset: asset!)) } catch { done.resume(throwing: error) } }
                    }
                }
                note("finished video size=\(finished.size) length=\(finished.duration.seconds)")
                try await PhotosService.revert(newest())
                note("reverted adjusted=\(newest().hasAdjustments)")
            } catch { note("failed \(error)") }
        }
    }

    static func apply(to video: VideoModel) async {
        while video.phase == .loading { try? await Task.sleep(for: .milliseconds(50)) }
        if let id = UserDefaults.standard.string(forKey: "look"), let preset = Preset.builtIn.first(where: { $0.id == id }) { video.applyLook(Look(id: id, preset: preset)) }
        if UserDefaults.standard.bool(forKey: "auto") { await video.auto() }
        if UserDefaults.standard.bool(forKey: "better") { await video.betterVideo() }
        if UserDefaults.standard.string(forKey: "page") == "trim" { video.moveClip(start: 1.2, end: nil); video.moveClip(start: nil, end: 4.6); video.endClip() }
        if UserDefaults.standard.string(forKey: "page") == "motion" { video.setSpeed(0.25); video.startStabilizing(); await video.stabilizing?.value }
        await video.player.seek(to: .init(seconds: 1, preferredTimescale: 600))
    }

    static func apply(to editor: EditorModel) async {
        while editor.phase == .loading { try? await Task.sleep(for: .milliseconds(50)) }
        if let recipe { editor.apply { $0 = recipe }; editor.showsHistogram = true }
        if let path = UserDefaults.standard.string(forKey: "layers") {
            if let id = await editor.storePicture(URL(filePath: path)) { editor.addLayer(.picture(id)); editor.setLayer { $0.x = 0.2; $0.y = 0.72; $0.size = 0.3; $0.rotation = -8 } }
            editor.addLayer(.shape(.init(kind: .arrow))); editor.setLayer { $0.x = 0.8; $0.y = 0.75; $0.size = 0.2; $0.rotation = 45; $0.blend = .softLight }
            var text = Layer.Text(string: "ICELAND\nSummer"); text.font = .geometric
            editor.addLayer(.text(text)); editor.setLayer { $0.y = 0.3; $0.size = 0.12 }
            // Selecting: the top layer, the next tap finds nothing below, the arrow lies elsewhere.
            let area = CGRect(x: 0, y: 0, width: 900, height: 600), title = editor.selectedLayer
            editor.selectedLayer = nil
            editor.selectLayer(at: CGPoint(x: 450, y: 420), in: area); let first = editor.selectedLayer == title
            editor.selectLayer(at: CGPoint(x: 450, y: 420), in: area); let second = editor.selectedLayer == nil
            editor.selectLayer(at: CGPoint(x: 720, y: 150), in: area); let third = editor.layer?.symbol == "arrow.right"
            // Typing becomes one step after a pause.
            editor.selectedLayer = title
            let before = editor.recipe, steps = editor.history.steps.count
            for word in ["ICELAND", "ICELAND\nSum", "ICELAND\nSummer 26"] {
                editor.changeWithPause("text") { editor.changeLayer { if case .text(var text) = $0.content { text.string = word; $0.content = .text(text) } } }
            }
            let isOpen = editor.isInteracting
            for _ in 0..<60 where editor.isInteracting { try? await Task.sleep(for: .milliseconds(50)) }
            let isClosed = !editor.isInteracting && editor.history.steps.count == steps + 1
            editor.undo()
            let isUndone = editor.recipe == before
            // A slider that starts during the pause is a step of its own, and the pause does not end it.
            let count = editor.history.index
            editor.changeWithPause("text") { editor.changeLayer { if case .text(var text) = $0.content { text.string = "A"; $0.content = .text(text) } } }
            editor.changeLayer { $0.opacity = 70 }
            try? await Task.sleep(for: .seconds(1))
            let isDragging = editor.isInteracting
            editor.changeLayer { $0.opacity = 50 }
            editor.endChange()
            let isSplit = isDragging && editor.history.index == count + 2
            editor.undo()
            let isTextOnly = editor.layer?.opacity == 100
            editor.undo()
            // A picture from another device stops the export.
            let id = editor.selectedLayer
            editor.addLayer(.picture("00ff00ff"))
            var isStopped = false
            do { _ = try await editor.export(ExportSettings()) } catch PhotosError.missingPicture { isStopped = true } catch {}
            editor.undo()
            editor.selectedLayer = id
            print("LAYERS select=\(first && second && third) typing=\(isOpen && isClosed) undone=\(isUndone) slider=\(isSplit && isTextOnly) export=\(isStopped) restored=\(editor.recipe == before)"); fflush(stdout)
        }
        if UserDefaults.standard.bool(forKey: "auto") {
            let start = ContinuousClock.now
            await editor.auto()
            print("AUTO", ContinuousClock.now - start, editor.recipe.values)
        }
        if let id = UserDefaults.standard.string(forKey: "look"), let preset = Preset.builtIn.first(where: { $0.id == id }) { editor.applyLook(Look(id: id, preset: preset)) }
        if let names = UserDefaults.standard.string(forKey: "mask") { await addMasks(names.split(separator: ",").map(String.init), to: editor) }
        // `-spot 0.5,0.4`: heals a spot there, from the top left of the photo.
        if let place = UserDefaults.standard.string(forKey: "spot")?.split(separator: ",").compactMap({ Double($0) }), place.count == 2 {
            let start = ContinuousClock.now
            editor.retouching.mode = .heal
            for i in 0..<4 { editor.paintSpot(at: CGPoint(x: place[0] * 1000 + Double(i) * 8, y: place[1] * 1000), in: CGRect(x: 0, y: 0, width: 1000, height: 1000)) }
            editor.endSpot()
            while editor.retouching.isSearching { try? await Task.sleep(for: .milliseconds(10)) }
            print("SPOT", ContinuousClock.now - start, editor.recipe.retouch.last?.offset ?? .zero); fflush(stdout)
        }
        // `-background transparent|color|blur|depth`: with an oval instead of a real outline, because the simulator finds none.
        if let style = UserDefaults.standard.string(forKey: "background").flatMap(Background.Style.init) {
            guard let base = editor.previewBase else { return }
            var background = Background(subject: .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.25, height: 0.2, angle: 0), in: base, engine: .shared)
            background.style = style
            editor.apply { $0.background = background }
            editor.retouching.showsBackground = true
        }
        if let path = UserDefaults.standard.string(forKey: "copyLook") { print("COPYLOOK", await editor.copyLook(from: URL(filePath: path)), editor.recipe.look?.id ?? "-"); fflush(stdout) }
        // `-sky clouds|golden|sunset|storm|stars`: with a straight horizon in the middle, because the simulator finds no sky.
        if let kind = UserDefaults.standard.string(forKey: "sky").flatMap(Sky.Kind.init), let base = editor.previewBase {
            var sky = Sky(area: .linear(from: CGPoint(x: 0.5, y: 0.62), to: CGPoint(x: 0.5, y: 0.56)), in: base, engine: .shared)
            sky.kind = kind
            editor.apply { $0.sky = sky }
            editor.retouching.showsSky = true
        }
        if UserDefaults.standard.bool(forKey: "portrait") { editor.openPortrait() }
        // `-center YES` puts the subject into the middle of a smaller frame.
        if UserDefaults.standard.bool(forKey: "center") {
            editor.apply { $0.geometry.cropSize = 60; $0.geometry.cropShiftX = -100 }
            await editor.centerSubject()
            print("CENTER", editor.recipe.geometry.crop); fflush(stdout)
        }
        if UserDefaults.standard.bool(forKey: "upright") {
            await editor.straightenAutomatically()
            print("UPRIGHT", editor.recipe.geometry.perspectiveVertical, editor.recipe.geometry.straighten); fflush(stdout)
        }
        editor.showsSplit = UserDefaults.standard.bool(forKey: "split")
        if let zoom = UserDefaults.standard.string(forKey: "zoom").flatMap(Double.init) { editor.zoom = zoom; editor.splitPosition = 0.3 }
        if sheet == "history" {
            for version in editor.versions { editor.removeVersion(version) }
            editor.saveVersion(named: "Test")
            await editor.auto()
            editor.apply { $0[.contrast] = 22 }
            editor.applyLook(Look(id: "cinematic.teal-dusk", preset: Preset.builtIn.first { $0.id == "cinematic.teal-dusk" }!))
            editor.apply { $0.setLookStrength(0.6) }
            editor.saveVersion(named: "Test 2")
            editor.apply { $0.geometry.rotateClockwise() }
            editor.undo()
            // Applying a version is one step, and going back returns exactly to the state before.
            let before = editor.recipe
            editor.applyVersion(editor.versions[1])
            let isApplied = editor.recipe == editor.versions[1].recipe
            editor.undo()
            print("VERSIONS applied=\(isApplied) undone=\(editor.recipe == before) count=\(editor.versions.count)")
            fflush(stdout)
            // The toolbar has to be on screen first.
            try? await Task.sleep(for: .seconds(1.5))
            editor.showsHistory = true
        }
    }

    /// `-mask subject,linear`: one mask per name. `-maskExposure -1` changes the last one. Also checks that a painted line is one undo step.
    private static func addMasks(_ names: [String], to editor: EditorModel) async {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        for kind in names.compactMap(MaskKind.init) {
            let start = ContinuousClock.now
            editor.addMask(kind)
            if editor.masking.pick != nil { editor.pickForMask(at: CGPoint(x: 0.5, y: 0.5)) }
            while editor.masking.isSearching { try? await Task.sleep(for: .milliseconds(20)) }
            print("MASK", kind.rawValue, ContinuousClock.now - start, "masks=\(editor.recipe.masks.count)", editor.notice.map { String(localized: $0) } ?? ""); fflush(stdout)
            guard kind == .brush else { continue }
            let empty = editor.recipe
            for i in 0...40 { editor.paint(at: CGPoint(x: 80 + Double(i) * 6, y: 150 + 60 * sin(Double(i) / 6)), in: rect, pressure: Double(i) / 40) }
            editor.endStroke()
            let painted = editor.recipe
            editor.undo()
            let isUndone = editor.recipe == empty
            editor.redo()
            editor.paint(at: CGPoint(x: 20, y: 20), in: rect)
            editor.cancelStroke()
            print("BRUSH painted=\(painted != empty) undone=\(isUndone) redoneAndCanceled=\(editor.recipe == painted)")
        }
        if let value = UserDefaults.standard.string(forKey: "maskExposure").flatMap(Double.init) { editor.maskValue(.exposure).wrappedValue = value; editor.endChange() }
        print("SIZE", (try? RecipeCoder.encode(editor.recipe).count) ?? 0)
        fflush(stdout)
    }

    /// `-merge exposures|panorama -files <path:path:…>`
    static var merge: MergeModel? {
        guard let kind = UserDefaults.standard.string(forKey: "merge").flatMap(Merger.Kind.init), let files = UserDefaults.standard.string(forKey: "files") else { return nil }
        return MergeModel(kind, files: files.split(separator: ":").map { URL(filePath: String($0)) })
    }

    /// Edits photos this test adds itself: Auto, a preset, pasting, and stopping halfway.
    static func runBatchTestIfAsked() {
        guard let path = UserDefaults.standard.string(forKey: "batchTest") else { return }
        let log = URL.documentsDirectory.appending(path: "batch-test.txt")
        var lines: [String] = []
        func note(_ text: String) { lines.append(text); try? lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8) }
        Task {
            do {
                nonisolated(unsafe) var ids: [String] = []
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    ids = (0..<6).compactMap { _ in PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: URL(filePath: path))?.placeholderForCreatedAsset?.localIdentifier }
                }
                func assets() -> [PHAsset] { ids.compactMap { PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject } }
                @MainActor func recipe(_ i: Int) async throws -> Recipe? {
                    let original = try await PhotosService.original(of: assets()[i]) { _ in }
                    PhotosService.removeCopy(original.url)
                    return original.recipe
                }
                let batch = BatchEditor()
                @MainActor func finish() async { while batch.isRunning { try? await Task.sleep(for: .milliseconds(20)) } }

                var start = ContinuousClock.now
                batch.run(.auto, on: Array(assets()[0..<2])); await finish()
                note("auto: done=\(batch.done) failures=\(batch.failures) time=\(ContinuousClock.now - start) \(try await recipe(0)?.values ?? [:])")

                let preset = Preset.builtIn[0]
                start = ContinuousClock.now
                batch.run(.preset(preset), on: Array(assets()[2..<4])); await finish()
                let edited = try await recipe(3)
                note("preset: failures=\(batch.failures) time=\(ContinuousClock.now - start) matches=\(edited?.withoutLook.isIdentity == true && edited?.curves == preset.recipe.curves)")

                note("copied=\(await BatchEditor.copyEdits(from: assets()[2]))")
                if let copied = EditClipboard.shared.recipe { batch.run(.paste(copied), on: [assets()[4]]); await finish() }
                note("paste matches=\(try await recipe(4) == recipe(2))")

                let before = assets().map(\.modificationDate)
                batch.run(.preset(Preset.builtIn[10]), on: assets())
                while batch.done < 1 { try? await Task.sleep(for: .milliseconds(5)) }
                batch.cancel(); await finish()
                note("stopped after \(batch.done) of 6, unchanged=\(before == assets().map(\.modificationDate))")
                note("done")
            } catch { note("failed: \(error)") }
        }
    }

    static func prepare() {
        if let name = UserDefaults.standard.string(forKey: "icon"), let icon = AppIcon(rawValue: name) {
            Task { try? await Task.sleep(for: .seconds(1)); do { try await icon.use(); print("ICON", AppIcon.current.rawValue) } catch { print("ICON failed", error) }; fflush(stdout) }
        }
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: "openFile") { file = URL(filePath: path) }
        tool = defaults.string(forKey: "tool").flatMap(EditorTool.init)
    }

    /// Saves, reopens and reverts a photo this test adds itself, then looks for the size limit of adjustment data.
    static func runPhotosTestIfAsked() {
        guard let path = UserDefaults.standard.string(forKey: "photosTest") else { return }
        let log = URL.documentsDirectory.appending(path: "photos-test.txt")
        var lines: [String] = []
        func note(_ text: String) { lines.append(text); try? lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8) }
        Task {
            do {
                nonisolated(unsafe) var id = ""
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    id = PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: URL(filePath: path))?.placeholderForCreatedAsset?.localIdentifier ?? ""
                }
                func asset() -> PHAsset { PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject! }
                let first = EditorModel(item: .asset(asset()))
                await first.open()
                note("opened \(first.phase) raw=\(first.source?.isRAW ?? false) size=\(first.source?.fullSize ?? .zero)")
                first.apply { $0[.exposure] = 1; $0.geometry.rotateClockwise() }
                let wanted = first.recipe
                note("saved \(await first.save()) edited=\(asset().hasAdjustments) shown=\(asset().pixelWidth)x\(asset().pixelHeight)")
                first.close()

                let second = EditorModel(item: .asset(asset()))
                await second.open()
                note("reopened recipe matches=\(second.recipe == wanted) original size kept=\(second.source?.fullSize == first.source?.fullSize)")
                second.revert()
                note("reverted \(await second.save()) edited=\(asset().hasAdjustments)")
                second.close()

                for size in [RecipeCoder.photosLimit] + (UserDefaults.standard.string(forKey: "photosTestSize").flatMap(Int.init).map { [$0] } ?? []) {
                    let original = try await PhotosService.original(of: asset()) { _ in }
                    let output = PHContentEditingOutput(contentEditingInput: original.input)
                    output.adjustmentData = PHAdjustmentData(formatIdentifier: "app.rawly.test", formatVersion: "1", data: Data(repeating: 7, count: size))
                    var settings = ExportSettings()
                    settings.format = .jpeg
                    try RenderEngine.shared.export(PhotoSource(url: original.url), recipe: Recipe(), settings: settings, to: output.renderedContentURL)
                    let target = asset()
                    nonisolated(unsafe) let finished = output
                    do {
                        try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetChangeRequest(for: target).contentEditingOutput = finished }
                        let options = PHContentEditingInputRequestOptions()
                        options.canHandleAdjustmentData = { _ in true }
                        let count = await withCheckedContinuation { done in
                            asset().requestContentEditingInput(with: options) { @Sendable input, _ in done.resume(returning: input?.adjustmentData?.data.count ?? -1) }
                        }
                        note("adjustment data \(size) bytes: stored, read back \(count)")
                    } catch { note("adjustment data \(size) bytes: rejected, \(error)"); break }
                    try await PhotosService.revert(asset())
                }
                note("done")
            } catch { note("failed: \(error)") }
        }
    }
}
#endif
