import CoreImage
import Foundation
import ImageIO
import Metal
import simd
import Testing
import UniformTypeIdentifiers
@testable import RawlyEngine

/// Runs only with RAWLY_BENCH=<folder>. Writes sample files there and prints timings for a 48 MP RAW file.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RAWLY_BENCH"] != nil)) struct Benchmarks {
    let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_BENCH"] ?? "/tmp")

    static func landscape(_ u: Double, _ v: Double) -> SIMD3<Double> {
        func ridge(_ base: Double, _ size: Double, _ seed: Double) -> Double {
            base + size * (sin(u * 5 + seed) * 0.5 + sin(u * 13 + seed * 2) * 0.25 + sin(u * 41 + seed * 3) * 0.08 + sin(u * 97 + seed) * 0.03)
        }
        let sun = exp(-pow((u - 0.68) * 5, 2) - pow((v - 0.46) * 7, 2))
        var c = SIMD3(0.10, 0.22, 0.50) * (1 - v * 1.3) + SIMD3(0.95, 0.42, 0.14) * pow(v * 1.7, 3) * 0.9 + SIMD3(1.0, 0.75, 0.4) * sun * 0.8
        let cloud = max(sin(u * 9 + v * 30) * sin(u * 23 - v * 17) * sin(v * 40 + 1), 0)
        c += SIMD3(0.5, 0.32, 0.28) * cloud * 0.5 * (1 - v)
        if v > ridge(0.52, 0.06, 1) { c = SIMD3(0.22, 0.17, 0.26) + SIMD3(0.3, 0.14, 0.05) * sun }
        if v > ridge(0.62, 0.07, 4) { c = SIMD3(0.07, 0.075, 0.11) }
        if v > ridge(0.76, 0.05, 7) {
            let grass = 0.6 + 0.4 * sin(u * 700 + sin(v * 300) * 3) * sin(v * 420)
            c = SIMD3(0.030, 0.045, 0.018) * grass * (1 + 2 * u)
        }
        return simd_clamp(c, .zero, .one)
    }

    @Test func writeSamples() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let w = 3000, h = 2000
        let cg = Samples.engine.context.createCGImage(Samples.base(width: w, height: h, color: Self.landscape).image, from: CGRect(x: 0, y: 0, width: w, height: h),
                                                      format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))!
        let destination = CGImageDestinationCreateWithURL(folder.appending(path: "landscape.jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func raw48() async throws {
        let clock = ContinuousClock(), engine = Samples.engine
        engine.warmUp()
        let file = try Samples.dng(in: folder, width: 8064, height: 6048)
        let source = try PhotoSource(url: file)
        var options = RawOptions()
        options.decoderVersion = await source.prepareDecoder(pinned: nil)
        print("BENCH decoder \(options.decoderVersion ?? "-")")
        for version in Set([options.decoderVersion, "8.dng"]) {
            options.decoderVersion = version
            for run in ["first", "second"] {
                let time = try clock.measure { _ = try engine.decode(source, options: options, longEdge: 2200) }
                print("BENCH \(version ?? "-") preview decode \(run): \(time)")
            }
        }
        options.decoderVersion = source.preferredDecoder
        let preview = try engine.decode(source, options: options, longEdge: 2200)
        var recipe = Recipe()
        recipe.raw = options
        recipe.apply(Preset.builtIn.first { $0.id == "film.late-summer" }!)
        recipe[.highlights] = -40; recipe[.shadows] = 40; recipe[.clarity] = 20; recipe[.vibrance] = 20; recipe[.sharpening] = 30; recipe[.vignette] = -20
        let texture = engine.device!.makeTexture(descriptor: {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 2200, height: 1650, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite, .renderTarget]
            return d
        }())!
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.colorSpace = Pipeline.workingSpace
        let frames = 60
        // Each stage alone, to see where the time goes.
        let sliders = { var r = recipe; r.curves = Curves(); r.mixer = ColorMixer(); r.grading = Grading(); r[.bloom] = 0; r[.grain] = 0; return r }()
        var curves = sliders, mixer = sliders, grading = sliders, effects = sliders
        curves.curves = recipe.curves; mixer.mixer = recipe.mixer; grading.grading = recipe.grading
        effects[.bloom] = recipe[.bloom]; effects[.grain] = recipe[.grain]
        for (name, stage) in [("sliders only", sliders), ("+curves", curves), ("+mixer", mixer), ("+grading", grading), ("+bloom, grain", effects)] {
            var stage = stage
            let time = try clock.measure {
                for i in 0..<30 {
                    stage[.exposure] = Double(i) / 30
                    let image = Pipeline.render(preview, stage, .init(hdr: true))
                    _ = try engine.context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
                }
            }
            print("BENCH slider frame \(name): \(time / 30)")
        }
        let time = try clock.measure {
            for i in 0..<frames {
                recipe[.exposure] = Double(i) / 60
                let image = Pipeline.render(preview, recipe, .init(hdr: true))
                _ = try engine.context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
            }
        }
        print("BENCH slider frame: \(time / frames)")
        // The old-camera looks need the most steps.
        for id in ["vintage.super-eight", "vintage.pushed-film", "travel.grand-facade"] {
            var look = Preset.builtIn.first { $0.id == id }!.apply(to: Recipe())
            let frame = try clock.measure {
                for i in 0..<30 {
                    look[.exposure] = Double(i) / 30
                    let image = Pipeline.render(preview, look, .init(hdr: true))
                    _ = try engine.context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
                }
            }
            let export = try clock.measure { try engine.export(source, recipe: look, settings: ExportSettings(), to: folder.appending(path: "bench.heic")) }
            print("BENCH \(id) frame \(frame / 30) export \(export)")
        }
        for format in [ExportSettings.Format.heic, .jpeg] {
            var settings = ExportSettings()
            settings.format = format
            let url = folder.appending(path: "bench.\(format.rawValue)")
            print("BENCH full export \(format): \(try clock.measure { try engine.export(source, recipe: recipe, settings: settings, to: url) })")
        }
    }

    /// What each group of sliders in a mask costs. Quick: uses a drawn photo in the size of the preview.
    @Test func masks() throws {
        let base = Samples.base(width: 2200, height: 1650, fullWidth: 4032), engine = Samples.engine, clock = ContinuousClock()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 2200, height: 1650, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        let destination = CIRenderDestination(mtlTexture: engine.device!.makeTexture(descriptor: d)!, commandBuffer: nil)
        destination.colorSpace = Pipeline.workingSpace
        let sets: [(String, [Adjustment: Double])] = [("none", [:]), ("exposure", [.exposure: 0.4]), ("saturation", [.saturation: 10]), ("shadows", [.shadows: 20]), ("texture", [.texture: 20]), ("all", [.exposure: 0.4, .shadows: 20, .saturation: 10, .texture: 20])]
        for hasGlobal in [false, true] {
            for (name, values) in sets {
                var recipe = Recipe()
                if hasGlobal { recipe[.shadows] = 30; recipe[.texture] = 15; recipe[.vibrance] = 10 }
                if !values.isEmpty {
                    var mask = Mask(parts: [MaskPart(shape: .linear(from: CGPoint(x: 0.5, y: 0.9), to: CGPoint(x: 0.5, y: 0.4)))])
                    for (k, v) in values { mask[k] = v }
                    recipe.masks = [mask]
                }
                var times: [Duration] = [], info: CIRenderInfo?
                for i in 0..<60 {
                    recipe[.exposure] = Double(i) / 60
                    times.append(try clock.measure {
                        let image = Pipeline.render(base, recipe, .init(hdr: true))
                        info = try engine.context.startTask(toRender: image, from: image.extent, to: destination, at: .zero).waitUntilCompleted()
                    })
                }
                print("BENCH mask", hasGlobal ? "with sliders" : "alone", name, times.sorted()[30], "gpu", info!.kernelExecutionTime, "passes", info!.passCount, "pixels", info!.pixelsProcessed)
            }
        }
    }
}
