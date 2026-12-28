import AVFoundation
import CoreImage
import Foundation
import Metal
import RawlyEngine

/// Real numbers from a real device. Starts only with `-speedTest <file in Library/Caches>` from the Mac and writes
/// `speed-test.txt` next to that file. It never touches the photo library.
nonisolated enum SpeedTest {
    /// In megabytes, before the system closes the app.
    private static var freeMemory: Int {
        #if os(iOS)
        os_proc_available_memory() / 1_000_000
        #else
        0
        #endif
    }

    static func runIfAsked() {
        guard let name = UserDefaults.standard.string(forKey: "speedTest"), !name.contains("/") else { return }
        let file = URL.cachesDirectory.appending(path: name), log = URL.cachesDirectory.appending(path: "speed-test.txt")
        Task.detached(priority: .userInitiated) {
            var lines: [String] = []
            func note(_ text: String) { lines.append(text); try? lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8) }
            do { try await run(file, note); note("done") } catch { note("failed: \(error)") }
        }
    }

    private static func run(_ file: URL, _ note: (String) -> Void) async throws {
        let clock = ContinuousClock(), engine = RenderEngine.shared
        func seconds(_ d: Duration) -> String { String(format: "%.4f s", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) }
        if file.pathExtension == "mov" {
            let source = try await VideoSource(asset: AVURLAsset(url: file)), out = URL.temporaryDirectory.appending(path: "export-speed.mov")
            defer { try? FileManager.default.removeItem(at: out) }
            var moving = Recipe(); moving.motion = Motion(); moving.motion!.stabilization = 50
            note("measure movement: \(seconds(try await clock.measure { try await Stabilizer.analyze(source) }))")
            note("stabilized: \(seconds(try await clock.measure { try await VideoRenderer.export(source, recipe: moving, to: out) }))")
            moving.motion!.speed = 0.25; moving.clip = ClipRange(start: 0, end: 2)
            note("2 s four times slower: \(seconds(try await clock.measure { try await VideoRenderer.export(source, recipe: moving, to: out) })), \((try await VideoSource(asset: AVURLAsset(url: out))).duration.seconds) s long, peak \(memory().peak / 1_048_576) MB")
            note("video \(Int(source.size.width))x\(Int(source.size.height)) \(source.duration.seconds) s hdr=\(source.isHDR)")
            for id in ["clean.pure", "cinematic.blockbuster", "night.clear-night"] {
                let recipe = Preset.builtIn.first { $0.id == id }!.apply(to: Recipe())
                // The first line has the size of the preview, so it says if playback stays smooth.
                for edge in [1280, nil] as [CGFloat?] {
                    let start = clock.now
                    try await VideoRenderer.export(source, recipe: recipe, to: out, longEdge: edge)
                    note("\(id) \(edge.map { "preview \(Int($0))" } ?? "full"): \(seconds(clock.now - start))")
                }
            }
            return
        }
        let source = try PhotoSource(url: file)
        note("photo \(Int(source.fullSize.width))x\(Int(source.fullSize.height)) raw=\(source.isRAW)")
        var recipe = Recipe()
        let prepare = await clock.measure { recipe.raw.decoderVersion = await source.prepareDecoder(pinned: nil) }
        note("decoder \(recipe.raw.decoderVersion ?? "-") ready after \(seconds(prepare))")
        var base: BaseImage!
        for run in ["first", "second"] { note("preview \(run): \(seconds(try clock.measure { base = try engine.decode(source, options: recipe.raw, longEdge: 2200) }))") }

        var analysis: AutoAdjust.Analysis!
        note("auto: \(seconds(await clock.measure { analysis = await AutoAdjust.analyze(base, geometry: Geometry(), engine: engine); _ = AutoAdjust.apply(analysis, to: recipe, base: base, engine: engine) }))")

        recipe.apply(Preset.builtIn.first { $0.id == "film.late-summer" }!)
        recipe[.highlights] = -40; recipe[.shadows] = 40; recipe[.clarity] = 20; recipe[.sharpening] = 30; recipe[.vignette] = -20
        let size = base.image.extent.size
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(size.width), height: Int(size.height), mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        guard let texture = engine.device?.makeTexture(descriptor: descriptor) else { return }
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.colorSpace = Pipeline.workingSpace
        // Five masks of every kind, each with several sliders.
        var masks: [Mask] = []
        do {
            var stroke = BrushStroke(radius: 0.05, hardness: 0.4)
            for i in 0..<400 { stroke.add(CGPoint(x: 0.1 + 0.8 * Double(i) / 400, y: 0.5 + 0.3 * sin(Double(i) / 20))) }
            var shapes: [MaskShape] = [.brush(strokes: [stroke]), .linear(from: CGPoint(x: 0.5, y: 1), to: CGPoint(x: 0.5, y: 0.5)), .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.2, height: 0.3, angle: 20), .luminance(low: 0.6, high: 1)]
            let small = base!
            for kind in [MaskShape.Area.object, .subject, .person] {
                let start = clock.now
                do { shapes.append(try await AreaFinder.find(kind, at: CGPoint(x: 0.5, y: 0.5), in: small, engine: engine)); note("find \(kind): \(seconds(clock.now - start))") }
                catch { note("find \(kind): \(seconds(clock.now - start)) \(error)") }
            }
            if shapes.count < 5 { shapes.append(.color(like: SIMD3(0.2, 0.3, 0.5))) }
            for shape in shapes.prefix(5) {
                var mask = Mask(parts: [MaskPart(shape: shape)])
                mask[.exposure] = 0.4; mask[.shadows] = 20; mask[.saturation] = 10; mask[.texture] = 20
                masks.append(mask)
            }
        }
        for (isSplit, count) in [(false, 0), (true, 0), (false, 1), (false, 5)] {
            recipe.masks = Array(masks.prefix(count))
            var times: [Double] = []
            for i in 0..<90 {
                recipe[.exposure] = Double(i) / 90
                let time = try clock.measure {
                    var image = Pipeline.render(base, recipe, .init(hdr: true))
                    if isSplit { image = Pipeline.render(base, Recipe(), .init(hdr: true)).cropped(to: CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)).composited(over: image) }
                    _ = try engine.context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
                }
                times.append(Double(time.components.attoseconds) / 1e15)
            }
            times.sort()
            note("slider frame\(isSplit ? " in split view" : count > 0 ? " with \(count) masks" : ""): median \(String(format: "%.1f", times[45])) ms, slowest 5 % over \(String(format: "%.1f", times[85])) ms")
        }
        // The same as the editor while a slider moves: an upright 3:4 photo fills the width of the screen, 1320 x 1760 pixels, with masks 0.8 of that.
        if let small = engine.reduced(base, longEdge: 1408) {
            let area = CGRect(origin: .zero, size: small.image.extent.size)
            recipe.masks = masks
            var times: [Double] = []
            for i in 0..<90 {
                recipe.masks[0][.exposure] = Double(i) / 90
                let time = try clock.measure { _ = try engine.context.startTask(toRender: Pipeline.render(small, recipe, .init(hdr: true)), from: area, to: destination, at: .zero).waitUntilCompleted() }
                times.append(Double(time.components.attoseconds) / 1e15)
            }
            times.sort()
            note("slider frame as shown with 5 masks: median \(String(format: "%.1f", times[45])) ms, slowest 5 % over \(String(format: "%.1f", times[85])) ms")
        }
        for i in 0..<5 {
            var stroke = BrushStroke(radius: 0.02, hardness: 0.7)
            for k in 0..<6 { stroke.add(CGPoint(x: 0.2 + 0.12 * Double(i) + 0.004 * Double(k), y: 0.4 + 0.05 * Double(i))) }
            var offset: CGPoint?
            let search = clock.measure { offset = Retoucher.findSource(for: stroke, mode: .heal, in: base, engine: engine) }
            recipe.retouch.append(RetouchSpot(mode: .heal, stroke: stroke, offset: offset ?? CGPoint(x: 0.1, y: 0)))
            let heal = clock.measure { _ = Retoucher.apply(recipe.retouch, to: base) }
            if i == 0 || i == 4 { note("heal spot \(i + 1): search \(seconds(search)), apply \(seconds(heal))") }
        }
        for format in [ExportSettings.Format.heic, .jpeg, .heic] {
            var settings = ExportSettings()
            settings.format = format
            let url = URL.cachesDirectory.appending(path: "speed-test-export")
            note("full export \(format) with \(recipe.masks.count) masks, \(recipe.retouch.count) spots: \(seconds(try clock.measure { try engine.export(source, recipe: recipe, settings: settings, to: url) }))")
            try? FileManager.default.removeItem(at: url)
            note("memory now: \(memory().now / 1_048_576) MB, peak \(memory().peak / 1_048_576) MB")
        }
        // The hardest case: a 48 megapixel photo with five masks and five layers, three of them pictures.
        do {
            let factor = (48e6 / (source.fullSize.width * source.fullSize.height)).squareRoot(), full = try engine.decode(source, options: recipe.raw)
            let huge = URL.temporaryDirectory.appending(path: "export-huge.heic"), out = URL.temporaryDirectory.appending(path: "export-out.heic")
            defer { for url in [huge, out] { try? FileManager.default.removeItem(at: url) } }
            try engine.context.writeHEIFRepresentation(of: full.image.transformed(by: .init(scaleX: factor, y: factor)), to: huge, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            var hard = recipe
            var ids: [String] = []
            for i in 0..<3 {
                let picture = base.image.applyingFilter("CIHueAdjust", parameters: ["inputAngle": Double(i)]).transformed(by: .init(scaleX: 1.8, y: 1.8))
                if let cg = engine.context.createCGImage(picture, from: picture.extent) { ids.append(try PictureStore.shared.add(cg)) }
            }
            defer { for id in ids { PictureStore.shared.remove(id) } }
            hard.layers = ids.enumerated().map { i, id in var layer = Layer(.picture(id)); layer.x = 0.25 + 0.25 * Double(i); layer.rotation = Double(i) * 20; layer.blend = [.normal, .softLight, .screen][i]; return layer }
            hard.layers += [Layer(.text(.init(string: "Rawly"))), Layer(.shape(.init(kind: .star)))]
            note("full export 48 MP with 5 masks, 5 layers, 5 spots: \(seconds(try clock.measure { try engine.export(PhotoSource(url: huge), recipe: hard, settings: ExportSettings(), to: out) })), peak \(memory().peak / 1_048_576) MB")
            if let small = engine.reduced(base, longEdge: 1408) {
                let area = CGRect(origin: .zero, size: small.image.extent.size)
                var times: [Double] = []
                for i in 0..<90 {
                    hard.layers[0].x = Double(i) / 90
                    let time = try clock.measure { _ = try engine.context.startTask(toRender: Pipeline.render(small, hard, .init(hdr: true)), from: area, to: destination, at: .zero).waitUntilCompleted() }
                    times.append(Double(time.components.attoseconds) / 1e15)
                }
                times.sort()
                note("moving a layer with 5 masks, 5 layers: median \(String(format: "%.1f", times[45])) ms, slowest 5 % over \(String(format: "%.1f", times[85])) ms")
            }
        } catch { note("hardest case: \(error)") }
        do { note("AI noise reduction: \(seconds(try await clock.measure { try await Cleaner.prepare(source, options: recipe.raw, engine: engine) { _ in } })), peak \(memory().peak / 1_048_576) MB") } catch { note("AI noise reduction: \(error)") }
        do { note("find sky: \(seconds(try await clock.measure { _ = Sky(area: try await AreaFinder.find(.sky, in: base, engine: engine), in: base, engine: engine) }))") } catch { note("find sky: \(error)") }
        do { note("find faces: \(seconds(try await clock.measure { _ = try await Portrait.find(in: base, engine: engine) }))") } catch { note("find faces: \(error)") }
        // Twice as large: up to 48 megapixels in the end.
        do {
            let large = FileManager.default.temporaryDirectory.appending(path: "large.heic"), begin = ContinuousClock.now
            try await engine.exportEnlarged(source, recipe: Recipe(), settings: ExportSettings(), factor: 2, to: large) { part in print("ENLARGE", part, ProcessInfo.processInfo.systemUptime); fflush(stdout) }
            note("enlarged 2x: \(seconds(begin.duration(to: .now)))")
            try? FileManager.default.removeItem(at: large)
        } catch { note("enlarged 2x: \(error)") }
        note("memory peak: \(memory().peak / 1_048_576) MB, heat state \(ProcessInfo.processInfo.thermalState.rawValue)")
    }

    private static func memory() -> (now: Int64, peak: Int64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? (Int64(info.phys_footprint), info.ledger_phys_footprint_peak) : (0, 0)
    }
}
