import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import Testing
import Vision
@testable import RawlyEngine

/// Looks at presets on real photos: `RAWLY_GALLERY=<folder> swift test --filter Gallery`.
/// Reads `<folder>/photos` and writes one sheet per group. `RAWLY_GALLERY_ONLY=<text>` limits the presets.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["RAWLY_GALLERY"] != nil))
struct Gallery {
    @Test func sheets() throws {
        let environment = ProcessInfo.processInfo.environment, folder = URL(filePath: environment["RAWLY_GALLERY"]!)
        let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "photos"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var photos: [(BaseImage, Recipe)] = try files.map { file in
            let base = try Samples.engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 420)
            return (base, Recipe())
        }
        // Skin from light to dark, lit from the left, plus a gray ramp.
        let skins: [SIMD3<Double>] = [[0.78, 0.56, 0.45], [0.60, 0.38, 0.27], [0.42, 0.24, 0.15], [0.22, 0.12, 0.07], [0.09, 0.05, 0.035]]
        photos.append((Samples.base(width: 420, height: 280) { u, v in
            let row = min(Int(v * 6), 5), light = 0.15 + 1.1 * (1 - u)
            return row == 5 ? SIMD3(repeating: u * u) : skins[row] * light
        }, Recipe()))
        for group in Preset.Group.allCases {
            let presets = Preset.builtIn.filter { $0.group == group && (environment["RAWLY_GALLERY_ONLY"].map($0.id.contains) ?? true) }
            guard !presets.isEmpty else { continue }
            let w = 250, h = 168, label = 16
            let context = CGContext(data: nil, width: photos.count * w, height: (presets.count + 1) * (h + label), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(gray: 0.1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            for (row, preset) in ([nil] + presets.map(Optional.some)).enumerated() {
                let y = context.height - (row + 1) * (h + label)
                for (column, photo) in photos.enumerated() {
                    guard let image = Samples.engine.thumbnail(photo.0, recipe: preset?.apply(to: photo.1) ?? photo.1) else { continue }
                    let box = CGRect(x: column * w, y: y, width: w - 4, height: h), scale = max(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
                    context.saveGState(); context.clip(to: box)
                    context.draw(image, in: CGRect(x: box.midX - CGFloat(image.width) * scale / 2, y: box.midY - CGFloat(image.height) * scale / 2, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale))
                    context.restoreGState()
                }
                context.setFillColor(gray: 1, alpha: 1)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: preset?.name ?? "Original", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 13, nil), .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.9, alpha: 1)]))
                context.textPosition = CGPoint(x: 4, y: y + h + 3); CTLineDraw(line, context)
            }
            let destination = CGImageDestinationCreateWithURL(folder.appending(path: "\(group.rawValue).jpg") as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    /// Before and after Auto, and old-camera looks at full size.
    @Test func autoAndGrain() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "better"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        var sheet = CIImage.empty()
        for (i, file) in files.enumerated() {
            let base = try engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 2200)
            let analysis = await AutoAdjust.analyze(base, geometry: Geometry(), engine: engine), recipe = AutoAdjust.apply(analysis, to: Recipe(), base: base, engine: engine)
            print("AUTO", file.lastPathComponent, analysis.scene, "p1 \(analysis.statistics.p1) p5 \(analysis.statistics.p5) p99 \(analysis.statistics.p99)", "occasion", analysis.occasion as Any, "haze", analysis.statistics.haze, "noise", analysis.statistics.noise, recipe.values)
            for (j, r) in [Recipe(), recipe].enumerated() {
                let image = Pipeline.render(base, r), scale = min(420 / image.extent.width, 280 / image.extent.height)
                let small = image.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: image.extent.width * scale, height: image.extent.height * scale))
                sheet = small.transformed(by: .init(translationX: Double((i % 2) * 2 + j) * 425 + Double(i % 2) * 15, y: Double(files.count / 2 - i / 2) * 290)).composited(over: sheet)
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "auto.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        let base = try engine.decode(PhotoSource(url: files[min(2, files.count - 1)]), options: RawOptions(), longEdge: 2200)
        var close = CIImage.empty()
        for (i, id) in ["vintage.cinema-1974", "vintage.disposable", "vintage.super-eight", "vintage.pushed-film", "vintage.newsreel", "vintage.digicam-2003"].enumerated() {
            let image = Pipeline.render(base, Preset.builtIn.first { $0.id == id }!.apply(to: Recipe())).cropped(to: CGRect(x: 1500, y: 700, width: 600, height: 450))
            close = image.transformed(by: .init(translationX: Double(i % 3) * 610 - 1500, y: Double(1 - i / 3) * 460 - 700)).composited(over: close)
        }
        try engine.context.writeJPEGRepresentation(of: close, to: folder.appending(path: "close.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Every photo next to the looks that are suggested for it.
    @Test func suggestions() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        let files = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "better"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for (page, start) in stride(from: 0, to: files.count, by: 6).enumerated() {
            var sheet = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 9 * 265, height: 6 * 225))
            for (i, file) in files[start..<min(start + 6, files.count)].enumerated() {
                let base = try engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 1000)
                let analysis = await AutoAdjust.analyze(base, geometry: Geometry(), engine: engine), corrected = AutoAdjust.apply(analysis, to: Recipe(), base: base, engine: engine)
                let looks = AutoAdjust.looks(for: analysis, corrected: corrected, base: base, engine: engine)
                print("LOOKS", file.lastPathComponent, analysis.scene, analysis.occasion.map(\.rawValue) ?? "-", looks.map(\.id).joined(separator: " "))
                let image = engine.context.createCGImage(Pipeline.render(base, Recipe()), from: base.image.extent.integral)!
                print("LABELS", file.lastPathComponent, try await ClassifyImageRequest().perform(on: image).filter { $0.confidence > 0.2 }.prefix(12).map { "\($0.identifier) \(($0.confidence * 100).rounded() / 100)" }.joined(separator: ", "))
                for (j, recipe) in ([Recipe()] + looks.map { $0.apply(to: corrected) }).enumerated() {
                    let image = Pipeline.render(base, recipe), scale = min(260 / image.extent.width, 220 / image.extent.height)
                    let small = image.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: image.extent.width * scale, height: image.extent.height * scale))
                    sheet = engine.stored(small.transformed(by: .init(translationX: Double(j) * 265, y: Double(5 - i) * 225)).composited(over: sheet)) ?? sheet
                }
            }
            try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "suggestions\(page).jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        }
    }

    /// The sky in red: before and after.
    @Test func sky() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var bases = try FileManager.default.contentsOfDirectory(at: folder.appending(path: "better"), includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { ($0.lastPathComponent, try engine.decode(PhotoSource(url: $0), options: RawOptions(), longEdge: 1536)) }
        bases.append(("facade", UprightTests.facade(vertical: 45, tilt: 2)))
        var sheet = CIImage.empty()
        for (i, (name, base)) in bases.enumerated() {
            let photo = try AreaFinder.photo(base, engine: engine), start = ContinuousClock.now, found = try? await SkyFinder.find(in: photo, engine: engine), time = ContinuousClock.now - start
            let mattes = [nil, found]
            if let found { print("DRAWING", name, SkyFinder.Small(photo)!.drawing(in: found)) }
            print("SKY", name, found.map { "share \(Double($0.pixels.count { $0 > 127 }) / Double($0.pixels.count))" } ?? "none", time)
            for (j, matte) in mattes.enumerated() {
                var image = CIImage(cgImage: photo)
                if let data = matte?.data, let mask = CIImage(data: data, options: [.colorSpace: NSNull()]) {
                    let fit = mask.transformed(by: .init(scaleX: image.extent.width / mask.extent.width, y: image.extent.height / mask.extent.height))
                    image = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: image.extent).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": image, "inputMaskImage": fit])
                }
                let scale = min(280 / image.extent.width, 190 / image.extent.height)
                sheet = image.transformed(by: .init(scaleX: scale, y: scale)).transformed(by: .init(translationX: Double((i % 3) * 2 + j) * 285 + Double(i % 3) * 15, y: Double(4 - i / 3) * 195)).composited(over: sheet)
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "sky.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// How far sharpness and texture in a preview are from the exported photo made smaller.
    @Test func sharpness() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        let full = try engine.decode(PhotoSource(url: folder.appending(path: "photos/IMG_0003.JPG")), options: RawOptions(), longEdge: 8000)
        for (name, sharpening, texture) in [("sharpness", 60.0, 0.0), ("texture", 0, 50)] {
            var recipe = Recipe()
            recipe[.sharpening] = sharpening; recipe[.texture] = texture
            for edge in [600.0, 1200, 2200] {
                let small = try #require(engine.reduced(full, longEdge: edge)), factor = small.image.extent.width / full.image.extent.width
                let truth = Pipeline.render(full, recipe).clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true).cropped(to: small.image.extent)
                let plain = Samples.pixels(small.image), wanted = Samples.pixels(truth), preview = Samples.pixels(Pipeline.render(small, recipe))
                func sum(_ a: [SIMD4<Float>], _ b: [SIMD4<Float>]) -> Float { zip(a, b).reduce(0) { $0 + abs($1.0.y - $1.1.y) } / Float(a.count) * 1000 }
                print("SHARP", name, edge, "error", sum(preview, wanted), "strength export", sum(wanted, plain), "preview", sum(preview, plain))
            }
        }
    }

    /// Photos with a new background: original, transparent (on green), white, blurred.
    @Test func backgrounds() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var sheet = CIImage.empty(), row = 0.0
        for name in ["photos/IMG_0001.JPG", "photos/IMG_0002.JPG", "better/a Big Sur Night Succulents.heic", "../samples/stock3.jpg", "../samples/flower.heic"] where FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
            let base = try engine.decode(PhotoSource(url: folder.appending(path: name)), options: RawOptions(), longEdge: 1800)
            guard let shape = try? await AreaFinder.find(.subject, in: base, engine: engine) else { print("BACKGROUND none", name); continue }
            for (i, style) in ([nil] + Background.Style.allCases).enumerated() {
                var recipe = Recipe()
                if let style { recipe.background = Background(subject: shape); recipe.background?.style = style }
                var image = Pipeline.render(base, recipe)
                image = image.composited(over: CIImage(color: CIColor(red: 0, green: 0.6, blue: 0.2)).cropped(to: image.extent))
                let scale = min(440 / image.extent.width, 330 / image.extent.height)
                sheet = image.transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true).transformed(by: .init(translationX: Double(i) * 450, y: row * 340)).composited(over: sheet)
            }
            row += 1
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "background.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// A small photo enlarged four times: only scaled, and with the model.
    /// Blur by distance: original, amount, result. The first photo has a real depth map.
    @Test func depth() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var sheet = CIImage.empty()
        for (i, name) in ["IMG_0006.HEIC", "IMG_0001.JPG", "IMG_0002.JPG"].enumerated() {
            let base = try engine.decode(PhotoSource(url: folder.appending(path: "photos/\(name)")), options: RawOptions(), longEdge: 1600)
            let shape = (try? await AreaFinder.find(.subject, in: base, engine: engine)) ?? .radial(center: CGPoint(x: 0.5, y: 0.4), width: 0.1, height: 0.2, angle: 0)
            var recipe = Recipe()
            recipe.background = Background(subject: shape, in: base, engine: engine)
            recipe.background?.style = .depth
            print("DEPTH", name, base.depth?.extent.size ?? .zero, recipe.background!.focus ?? -1, recipe.background!.ground ?? -1)
            let start = ContinuousClock.now, result = engine.stored(Pipeline.render(base, recipe))!
            print("DEPTH", ContinuousClock.now - start)
            for (j, image) in [Pipeline.render(base, Recipe()), DepthBlur.amount(recipe.background!, base), result].enumerated() {
                let scale = min(640 / image.extent.width, 480 / image.extent.height)
                sheet = image.transformed(by: .init(scaleX: scale, y: scale)).transformed(by: .init(translationX: Double(j) * 650, y: Double(2 - i) * 490)).composited(over: sheet)
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "depth.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Every computed sky on photos with a real outline of the sky.
    @Test func newSkies() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var sheet = CIImage.empty()
        for (i, name) in ["IMG_0001.JPG", "IMG_0003.JPG", "IMG_0005.JPG"].enumerated() {
            let base = try engine.decode(PhotoSource(url: folder.appending(path: "photos/\(name)")), options: RawOptions(), longEdge: 1200)
            guard let area = try? await AreaFinder.find(.sky, in: base, engine: engine) else { print("NOSKY", name); continue }
            for (j, kind) in ([nil] + Sky.Kind.allCases.dropLast().map { $0 }).enumerated() {
                var recipe = Recipe()
                if let kind { recipe.sky = Sky(area: area, in: base, engine: engine); recipe.sky?.choose(kind) }
                let image = engine.stored(Pipeline.render(base, recipe))!, scale = 640 / image.extent.width
                sheet = image.transformed(by: .init(scaleX: scale, y: scale)).transformed(by: .init(translationX: Double(j % 3) * 650, y: Double((2 - i) * 2 + 1 - j / 3) * 440)).composited(over: sheet)
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "newsky.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Noise added to clean photos: which way gets closest to the clean one? Error in dB, higher is better.
    @Test func noise() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var sheet = CIImage.empty()
        for (i, name) in ["IMG_0001.JPG", "IMG_0005.JPG"].enumerated() {
            let base = try engine.decode(PhotoSource(url: folder.appending(path: "photos/\(name)")), options: RawOptions(), longEdge: 1500), extent = base.image.extent
            for (j, level) in [0.35, 0.8].enumerated() {
                let clean = Samples.pixels(base.image), w = Int(extent.width)
                var random = SystemRandomNumberGenerator()
                func normal() -> Float { let u = Float.random(in: 1e-6...1, using: &random), v = Float.random(in: 0...1, using: &random); return (-2 * log(u)).squareRoot() * cos(2 * .pi * v) }
                // Like a sensor: more light, more noise, but less compared to the light.
                let noisy = clean.map { p in SIMD4<Float>(max(p.x + normal() * (p.x * 0.012 + 0.0004).squareRoot() * Float(level), 0), max(p.y + normal() * (p.y * 0.012 + 0.0004).squareRoot() * Float(level), 0), max(p.z + normal() * (p.z * 0.012 + 0.0004).squareRoot() * Float(level), 0), 1) }
                let data = noisy.withUnsafeBytes { Data($0) }
                let photo = engine.stored(CIImage(bitmapData: data, bytesPerRow: w * 16, size: extent.size, format: .RGBAf, colorSpace: Pipeline.workingSpace))!
                let noisyBase = BaseImage(image: photo, scale: 1, fullSize: extent.size, headroom: 1)
                func classic(_ v: Double) -> CIImage { var r = Recipe(); r[.noiseLuminance] = v; r[.noiseColor] = v; return engine.stored(Pipeline.render(noisyBase, r))! }
                func quality(_ image: CIImage) -> String {
                    func e(_ v: Float) -> Float { pow(min(max(v, 0), 1), 1 / 2.2) }
                    let p = Samples.pixels(image)
                    let sum = zip(p, clean).reduce(Float(0)) { $0 + pow(e($1.0.x) - e($1.1.x), 2) + pow(e($1.0.y) - e($1.1.y), 2) + pow(e($1.0.z) - e($1.1.z), 2) } / Float(p.count * 3)
                    return String(format: "%.1f", -10 * log10(sum))
                }
                let start = ContinuousClock.now
                func ai(_ image: CIImage) async throws -> CIImage {
                    let half = image.clampedToExtent().transformed(by: .init(scaleX: 0.5, y: 0.5), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: (extent.width / 2).rounded(), height: (extent.height / 2).rounded()))
                    return try await Upscaler.enlarge(engine.stored(half)!, factor: 2, engine: engine) { _ in }.clampedToExtent().cropped(to: extent)
                }
                let plain = try await ai(photo), time = ContinuousClock.now - start, first = try await ai(classic(50)), strong = try await ai(classic(100))
                let half = photo.clampedToExtent().transformed(by: .init(scaleX: 0.5, y: 0.5), highQualityDownsample: true).transformed(by: .init(scaleX: 2, y: 2)).cropped(to: extent)
                print("NOISE", name, level, "noisy", quality(photo), "classic 50", quality(classic(50)), "100", quality(classic(100)), "half", quality(half), "ai", quality(plain), "ai+50", quality(first), "ai+100", quality(strong), time)
                for (k, image) in [photo, classic(100), plain, strong, base.image].enumerated() {
                    sheet = image.cropped(to: CGRect(x: 640, y: 260, width: 380, height: 300)).transformed(by: .init(translationX: Double(k) * 390 - 640, y: Double((1 - i) * 2 + 1 - j) * 310 - 260)).composited(over: sheet)
                }
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "noise.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Four turned views of one real photo with different brightness, joined again. Files as in the app.
    @Test func panorama() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        let photo = try engine.decode(PhotoSource(url: folder.appending(path: "photos/IMG_0005.JPG")), options: RawOptions()).image, w = photo.extent.width, h = photo.extent.height
        let size = CGSize(width: 1500, height: 2000), focal = 26.0 / 36 * 2000
        var files: [PhotoSource] = [], sheet = CIImage.empty()
        for (i, angle) in [-0.6, -0.2, 0.2, 0.6].enumerated() {
            let roll = [0.0, 0.02, -0.015, 0.01][i]
            func corner(_ x: Double, _ y: Double) -> CIVector {
                var p = SIMD3((x - w / 2) * 0.72, (y - h / 2) * 0.72, focal)
                p = SIMD3(p.x * cos(angle) - p.z * sin(angle), p.y, p.x * sin(angle) + p.z * cos(angle))
                p = SIMD3(p.x * cos(roll) - p.y * sin(roll), p.x * sin(roll) + p.y * cos(roll), p.z)
                return CIVector(x: p.x / p.z * focal + size.width / 2, y: p.y / p.z * focal + size.height / 2)
            }
            let view = photo.applyingFilter("CIPerspectiveTransform", parameters: ["inputBottomLeft": corner(0, 0), "inputBottomRight": corner(w, 0), "inputTopLeft": corner(0, h), "inputTopRight": corner(w, h)])
                .composited(over: CIImage(color: CIColor(red: 0.1, green: 0.1, blue: 0.1))).applyingFilter("CIExposureAdjust", parameters: ["inputEV": [0, 0.4, -0.3, 0.2][i]]).cropped(to: CGRect(origin: .zero, size: size))
            let url = folder.appending(path: "view\(i).jpg")
            try engine.context.writeJPEGRepresentation(of: view.settingProperties(["{Exif}": ["FocalLenIn35mmFilm": 26]]), to: url, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
            files.append(try PhotoSource(url: url))
            sheet = view.transformed(by: .init(scaleX: 0.25, y: 0.25)).transformed(by: .init(translationX: Double(i) * 385, y: 1010)).composited(over: sheet)
        }
        let start = ContinuousClock.now, out = folder.appending(path: "panorama.heic")
        try Merger.merge(files, .panorama, engine: engine, to: out)
        let result = try #require(CIImage(contentsOf: out)), scale = min(1530 / result.extent.width, 1000 / result.extent.height)
        print("PANORAMA", ContinuousClock.now - start, result.extent.size)
        sheet = result.transformed(by: .init(scaleX: scale, y: scale)).composited(over: sheet)
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "panorama.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Top row and left column: the photos. Everything else: the photo of the row with the look of the column.
    @Test func matching() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        let names = ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0003.JPG", "IMG_0005.JPG", "IMG_0007.JPG"]
        let photos = try names.map { try engine.decode(PhotoSource(url: folder.appending(path: "photos/\($0)")), options: RawOptions(), longEdge: 600) }
        var sheet = CIImage.empty()
        func place(_ image: CIImage, _ x: Int, _ y: Int) {
            let scale = min(320 / image.extent.width, 240 / image.extent.height)
            sheet = image.transformed(by: .init(scaleX: scale, y: scale)).transformed(by: .init(translationX: Double(x) * 330, y: Double(5 - y) * 250)).composited(over: sheet)
        }
        for (i, photo) in photos.enumerated() {
            place(Pipeline.render(photo, Recipe()), i + 1, 0); place(Pipeline.render(photo, Recipe()), 0, i + 1)
            for (j, target) in photos.enumerated() where i != j {
                let start = ContinuousClock.now, preset = LookMatcher.match(photo, onto: target, recipe: Recipe(), name: "", engine: engine)
                if i == 0 { print("MATCH", ContinuousClock.now - start) }
                place(engine.stored(Pipeline.render(target, preset.apply(to: Recipe())))!, i + 1, j + 1)
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "matching.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    @Test func upscale() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        var sheet = CIImage.empty()
        for (i, name) in ["photos/IMG_0001.JPG", "photos/IMG_0003.JPG"].enumerated() {
            let base = try engine.decode(PhotoSource(url: folder.appending(path: name)), options: RawOptions(), longEdge: 1500)
            let start = ContinuousClock.now, large = try await Upscaler.enlarge(base.image, factor: 4, engine: engine) { _ in }
            print("UPSCALE", name, base.image.extent.size, large.extent.size, ContinuousClock.now - start)
            let plain = base.image.clampedToExtent().transformed(by: .init(scaleX: 4, y: 4))
            // Around the seam between the pieces, and a detail.
            for (j, spot) in [CGPoint(x: 1264 * 4 - 400, y: 200 * 4), CGPoint(x: 820 * 4, y: 380 * 4)].enumerated() {
                for (k, image) in [plain, large].enumerated() {
                    sheet = image.cropped(to: CGRect(origin: spot, size: CGSize(width: 800, height: 600))).transformed(by: .init(translationX: Double(k + j * 2) * 810 - spot.x, y: Double(i) * 610 - spot.y)).composited(over: sheet)
                }
            }
        }
        try engine.context.writeJPEGRepresentation(of: sheet, to: folder.appending(path: "upscale.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// A drawn building that leans, to try in the simulator.
    @Test func drawFacade() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!)
        try Samples.engine.context.writeJPEGRepresentation(of: UprightTests.facade(vertical: 45, tilt: 2).image, to: folder.appending(path: "facade.jpg"), colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
    }

    /// Photos without buildings must stay as they are.
    @Test func uprightOnPhotos() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), engine = Samples.engine
        for file in try FileManager.default.contentsOfDirectory(at: folder.appending(path: "better"), includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let base = try engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 2200)
            print("UPRIGHT photo", file.lastPathComponent, UprightDetector.find(base, geometry: Geometry(), engine: engine) as Any)
        }
    }

    /// Before and after Better Photo, for the photos in `better`. Boxes show what was found.
    /// Every effect as it was at 100 and at its new end.
    @Test func effects() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), w = 520, h = 390
        let items: [Adjustment] = [.grain, .grainSize, .fade, .bloom, .halation, .vignette, .oldLens, .lightLeak, .dust, .clarity, .texture, .dehaze]
        for name in ["street", "nightcity"] {
            let base = try Samples.engine.decode(PhotoSource(url: folder.appending(path: "better/\(name).jpg")), options: RawOptions(), longEdge: 1400)
            let context = CGContext(data: nil, width: 6 * w, height: 6 * h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for (i, item) in items.enumerated() {
                for (j, value) in [0, 100, item.range.upperBound].enumerated() {
                    var recipe = Recipe()
                    if item == .grainSize { recipe[.grain] = 100 }
                    recipe[item] = item == .vignette ? -value : value
                    let image = try #require(Samples.engine.thumbnail(base, recipe: recipe)), scale = Double(w) / Double(image.width)
                    let box = CGRect(x: (i % 2 * 3 + j) * w, y: (5 - i / 2) * h, width: w - 4, height: h - 4)
                    context.saveGState(); context.clip(to: box)
                    context.draw(image, in: CGRect(x: box.minX, y: box.midY - Double(image.height) * scale / 2, width: Double(w), height: Double(image.height) * scale))
                    context.restoreGState()
                }
            }
            let destination = CGImageDestinationCreateWithURL(folder.appending(path: "effects-\(name).jpg") as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    @Test func betterPhoto() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "better"), includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let w = 440, h = 330
        for (page, start) in stride(from: 0, to: files.count, by: 8).enumerated() {
            let part = files[start..<min(start + 8, files.count)]
            let context = CGContext(data: nil, width: 4 * w, height: part.count * h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for (row, file) in part.enumerated() {
                let base = try Samples.engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 1100)
                let analysis = await BetterPhoto.analyze(base, geometry: Geometry(), engine: Samples.engine)
                let corrected = BetterPhoto.corrected(analysis, Recipe(), base: base, engine: Samples.engine)
                let looks = BetterPhoto.looks(for: analysis)
                print("BETTER", file.lastPathComponent, analysis.scene, "night", analysis.isNight, "level", analysis.finding.straighten, analysis.finding.subjects.map { "\($0.kind)" }, "outline", analysis.outline != nil)
                var recipes = [Recipe()]
                for i in 0..<3 { var o = BetterPhoto.Options(); o.look = looks[0].id; o.framing = i; recipes.append(BetterPhoto.apply(o, analysis, corrected: corrected, to: Recipe(), source: base.image.extent.size)) }
                for (column, recipe) in recipes.enumerated() {
                    guard let image = Samples.engine.thumbnail(base, recipe: recipe) else { continue }
                    let box = CGRect(x: column * w, y: context.height - (row + 1) * h, width: w - 6, height: h - 6), scale = min(box.width / CGFloat(image.width), box.height / CGFloat(image.height))
                    let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale), place = CGRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height)
                    context.draw(image, in: place)
                    if column == 0 { for s in analysis.finding.subjects.prefix(1) { context.setStrokeColor(red: 1, green: 0.8, blue: 0, alpha: 1); context.setLineWidth(2)
                        context.stroke(CGRect(x: place.minX + s.box.minX * place.width, y: place.maxY - s.box.maxY * place.height, width: s.box.width * place.width, height: s.box.height * place.height)) } }
                }
            }
            let destination = CGImageDestinationCreateWithURL(folder.appending(path: "better\(page).jpg") as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
        }
    }

    /// Where "Center Subject" would put the middle.
    @Test func centers() async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!).appending(path: "better")
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) where file.pathExtension == "jpg" {
            let base = try Samples.engine.decode(PhotoSource(url: file), options: RawOptions(), longEdge: 1100)
            print("CENTER", file.lastPathComponent, await Composer.focus(in: base, geometry: Geometry(), engine: Samples.engine).map { String(format: "%.3f %.3f", $0.x, $0.y) } ?? "none")
        }
    }
}
