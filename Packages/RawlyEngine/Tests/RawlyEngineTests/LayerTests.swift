import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct LayerTests {
    static let photo = Samples.base(width: 400, height: 200) { u, _ in u < 0.75 ? SIMD3(0.2, 0.3, 0.4) : SIMD3(3, 3, 3) }

    static func render(_ layers: [Layer], subject: MaskShape? = nil, on base: BaseImage = photo, change: (inout Recipe) -> Void = { _ in }) -> [SIMD4<Float>] {
        var recipe = Recipe(); recipe.layers = layers; recipe.layerSubject = subject; change(&recipe)
        return Samples.pixels(Pipeline.render(base, recipe, .init(hdr: true)))
    }

    static func box(_ change: (inout Layer) -> Void = { _ in }) -> Layer {
        var shape = Layer.Shape(kind: .rectangle); shape.color = .init(red: 1, green: 0, blue: 0); shape.aspect = 0.5
        var layer = Layer(.shape(shape)); layer.size = 0.25; layer.x = 0.25; layer.y = 0.75; change(&layer)
        return layer
    }

    @Test func putsAShapeAtItsPlace() {
        let plain = Self.render([]), out = Self.render([Self.box()])
        // 100 x 50 pixels around (100, 50 from the top).
        for (x, y, covered) in [(100, 50, true), (56, 30, true), (144, 70, true), (40, 50, false), (160, 50, false), (100, 20, false), (100, 85, false), (100, 150, false), (350, 100, false)] {
            let p = out[y * 400 + x]
            if covered { #expect(p.x > 0.7 && p.y < 0.1, "\(x) \(y) \(p)") } else { #expect(p == plain[y * 400 + x], "\(x) \(y) \(p)") }
        }
        // Turned by 90 degrees it is tall.
        let turned = Self.render([Self.box { $0.rotation = 90 }])
        #expect(turned[10 * 400 + 100].x > 0.7 && turned[50 * 400 + 60] == plain[50 * 400 + 60])
        #expect(Self.render([Self.box { $0.isHidden = true }]) == plain)
    }

    @Test func turnsClockwise() {
        var line = Layer.Shape(kind: .line); line.color = .white
        var layer = Layer(.shape(line)); layer.size = 0.4; layer.rotation = 45
        let plain = Self.render([]), out = Self.render([layer])
        // Clockwise: the right end goes down.
        #expect(out[140 * 400 + 240].x > 0.8 && out[60 * 400 + 160].x > 0.8 && out[60 * 400 + 240] == plain[60 * 400 + 240])
    }

    @Test(arguments: Layer.Blend.allCases) func blends(mode: Layer.Blend) {
        let layer = Self.box { $0.blend = mode; $0.content = .shape({ var s = Layer.Shape(kind: .rectangle); s.color = .init(red: 0.5, green: 0.5, blue: 0.5); s.aspect = 0.5; return s }()) }
        let out = Self.render([layer])[50 * 400 + 100], s = pow(pow((0.5 + 0.055) / 1.055, 2.4), 1 / 2.2), b = SIMD3(pow(0.2, 1 / 2.2), pow(0.3, 1 / 2.2), pow(0.4, 1 / 2.2))
        func each(_ f: (Double) -> Double) -> SIMD3<Double> { SIMD3(f(b.x), f(b.y), f(b.z)) }
        let gray = b.x * 0.299 + b.y * 0.587 + b.z * 0.114
        let wanted: SIMD3<Double> = switch mode {
        case .normal: SIMD3(repeating: s)
        case .multiply: b * s
        case .screen: each { $0 + s - $0 * s }
        case .overlay: each { $0 < 0.5 ? 2 * $0 * s : 1 - 2 * (1 - $0) * (1 - s) }
        case .softLight: s > 0.5 ? each { $0 + (2 * s - 1) * (($0 > 0.25 ? $0.squareRoot() : ((16 * $0 - 12) * $0 + 4) * $0) - $0) } : each { $0 - (1 - 2 * s) * $0 * (1 - $0) }
        case .darken: each { min($0, s) }
        case .lighten: each { max($0, s) }
        case .color: SIMD3(repeating: gray)
        case .luminosity: b + (s - gray)
        }
        let seen = SIMD3(pow(Double(out.x), 1 / 2.2), pow(Double(out.y), 1 / 2.2), pow(Double(out.z), 1 / 2.2)), d = seen - wanted
        #expect(max(abs(d.x), abs(d.y), abs(d.z)) < 0.012, "\(mode) \(seen) \(wanted)")
    }

    @Test func opacityAndHighlights() {
        let half = Self.render([Self.box { $0.x = 0.9; $0.opacity = 50 }])[50 * 400 + 360]
        #expect(half.x > 1.5 && half.x < 3 && half.w == 1, "\(half)")
        #expect(Self.render([Self.box { $0.opacity = 0 }]) == Self.render([]))
    }

    @Test func staysBehindTheSubject() {
        let subject = MaskShape.radial(center: CGPoint(x: 0.25, y: 0.75), width: 0.05, height: 0.1, angle: 0)
        let out = Self.render([Self.box { $0.isBehindSubject = true }], subject: subject)
        #expect(abs(out[50 * 400 + 100].x - 0.2) < 0.05 && out[50 * 400 + 145].x > 0.6, "\(out[50 * 400 + 100]) \(out[50 * 400 + 145])")
    }

    @Test(arguments: Layer.Text.Font.allCases) func writesText(font: Layer.Text.Font) {
        var text = Layer.Text(string: "Hello\nIceland"); text.font = font; text.hasShadow = false; text.color = .init(red: 1, green: 1, blue: 0)
        var layer = Layer(.text(text)); layer.size = 0.12; layer.x = 0.4
        let plain = Self.render([]), out = Self.render([layer]), size = layer.bounds(in: CGSize(width: 400, height: 200))!
        var changed = 0, outside = 0
        for y in 0..<200 { for x in 0..<400 where out[y * 400 + x] != plain[y * 400 + x] { changed += 1; if abs(Double(x) - 160) > size.width / 2 + 1 || abs(Double(y) - 100) > size.height / 2 + 1 { outside += 1 } } }
        #expect(changed > 700 && outside == 0, "\(font) \(changed) \(outside)")
        // Nothing is cut off: the outermost row and column of the box are empty.
        let left = Int(160 - size.width / 2) + 1, right = Int(160 + size.width / 2) - 1
        #expect((0..<200).allSatisfy { y in out[y * 400 + left] == plain[y * 400 + left] && out[y * 400 + right] == plain[y * 400 + right] })
    }

    @Test func looksTheSameInEverySize() {
        var text = Layer(.text(.init(string: "Rawly"))); text.size = 0.2
        let small = Samples.base(width: 400, height: 200) { _, _ in SIMD3(repeating: 0.2) }, large = Samples.base(width: 1200, height: 600) { _, _ in SIMD3(repeating: 0.2) }
        let a = Self.render([text, Self.box()], on: small), b = Samples.pixels(CIImage(bitmapData: Self.render([text, Self.box()], on: large).withUnsafeBytes { Data($0) }, bytesPerRow: 1200 * 16, size: CGSize(width: 1200, height: 600), format: .RGBAf, colorSpace: Pipeline.workingSpace)
            .transformed(by: .init(scaleX: 1 / 3, y: 1 / 3), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 200)))
        let difference = zip(a, b).map { Double(abs($0.y - $1.y)) }.reduce(0, +) / Double(a.count)
        // Only the smoothed edges differ slightly.
        #expect(difference < 0.009, "\(difference)")
    }

    @Test func usesPictures() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); defer { try? FileManager.default.removeItem(at: folder) }
        let store = PictureStore(folder: folder), picture = Samples.base(width: 300, height: 300) { _, v in v < 0.5 ? SIMD3(0.8, 0.1, 0.1) : SIMD3(0.1, 0.1, 0.8) }
        let id = try store.add(#require(Samples.engine.context.createCGImage(picture.image, from: picture.image.extent)))
        var layer = Layer(.picture(id)); layer.size = 0.25
        let out = Samples.pixels(LayerRenderer.apply([layer], to: Self.photo.image, matte: { nil }, store: store))
        #expect(out[70 * 400 + 200].x > 0.6 && out[130 * 400 + 200].z > 0.6 && out[30 * 400 + 200].z < 0.45)
        // A picture from another device is left out.
        #expect(Samples.pixels(LayerRenderer.apply([Layer(.picture("abc"))], to: Self.photo.image, matte: { nil }, store: store)) == Samples.pixels(Self.photo.image))
    }

    @Test(arguments: Layer.Blend.allCases) func blackOverHighlights(mode: Layer.Blend) {
        // The highlight has the value 3.
        let black = Self.box { $0.x = 0.9; $0.blend = mode; $0.content = .shape({ var s = Layer.Shape(kind: .rectangle); s.color = .init(red: 0, green: 0, blue: 0); s.aspect = 0.5; return s }()) }
        let p = Self.render([black])[50 * 400 + 360].x
        switch mode {
        case .normal, .multiply, .darken, .overlay, .luminosity: if mode == .overlay { #expect(p > 2.9) } else { #expect(p < 0.02, "\(mode) \(p)") }
        default: #expect(p > 2.9, "\(mode) \(p)")
        }
    }

    @Test(arguments: Layer.Shape.Kind.allCases) func thinShapesStayVisible(kind: Layer.Shape.Kind) {
        var shape = Layer.Shape(kind: kind); shape.aspect = 0.02; shape.color = .init(red: 1, green: 0, blue: 0)
        var layer = Layer(.shape(shape)); layer.size = 0.25; layer.x = 0.25
        let plain = Self.render([]), out = Self.render([layer])
        #expect(out.allSatisfy { $0.x.isFinite } && zip(out, plain).filter { abs($0.x - $1.x) > 0.02 }.count > 20, "\(kind)")
    }

    private static let large = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 4000, height: 3000))

    @Test func releasesMemory() {
        let drawings = LayerRenderer.Drawings()
        // Different layers one after another, then one layer while typing.
        for i in 0..<12 { var layer = Layer(.text(.init(string: "Large \(i)"))); layer.size = 0.3
            _ = LayerRenderer.apply([layer], to: Self.large, matte: { nil }, drawings: drawings) }
        // The last few stay, the rest leaves as soon as other pictures are drawn.
        for _ in 0..<4 { _ = LayerRenderer.apply([], to: Self.large, matte: { nil }, drawings: drawings) }
        #expect(drawings.count == 12 && drawings.pixels > 0 && drawings.pixels <= LayerRenderer.Drawings.largest)
        var typed = Layer(.shape(.init(kind: .rectangle))); typed.size = 1
        let before = drawings.pixels
        for i in 0..<6 { var shape = Layer.Shape(kind: .rectangle); shape.color.red = Double(i) / 6; typed.content = .shape(shape)
            _ = LayerRenderer.apply([typed], to: Self.large, matte: { nil }, drawings: drawings) }
        #expect(drawings.pixels - before < LayerRenderer.Drawings.largest)
    }

    @Test func drawsLargeLayersOnce() {
        let drawings = LayerRenderer.Drawings(), small = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let layers = (0..<4).map { i in var shape = Layer.Shape(kind: .rectangle); shape.color.red = Double(i) / 4; var layer = Layer(.shape(shape)); layer.size = 1; return layer }
        // The canvas and a small preview take turns.
        for _ in 0..<5 {
            _ = LayerRenderer.apply(layers, to: Self.large, matte: { nil }, drawings: drawings)
            _ = LayerRenderer.apply(layers, to: small, matte: { nil }, drawings: drawings)
        }
        #expect(drawings.pixels > LayerRenderer.Drawings.largest && drawings.count == 8)
        // Without them, they leave.
        for _ in 0..<6 { _ = LayerRenderer.apply([], to: small, matte: { nil }, drawings: drawings) }
        #expect(drawings.pixels <= LayerRenderer.Drawings.largest)
    }

    @Test func enlargedCutoutsHideTheOldBackground() {
        // Red photo, cut out on the left. A see-through white layer lies over the removed right side.
        let base = Samples.base(width: 200, height: 100) { _, _ in SIMD3(0.8, 0, 0) }
        var recipe = Recipe(), layer = Self.box { $0.x = 0.8; $0.y = 0.5; $0.opacity = 50; $0.content = .shape(.init(kind: .rectangle)) }
        layer.size = 0.2; recipe.layers = [layer]
        let large = Samples.base(width: 400, height: 200) { _, _ in SIMD3(0.8, 0, 0) }.image
        let alpha = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200)).composited(over: CIImage(color: .clear).cropped(to: large.extent))
        let cut = large.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: large.extent), kCIInputMaskImageKey: alpha])
        let p = Samples.pixels(Pipeline.layers(recipe, on: cut, base: base))[100 * 400 + 320]
        #expect(abs(p.w - 0.5) < 0.02 && abs(p.x - p.y) < 0.02, "\(p)")
    }

    @Test func enlargedPhotosKeepTheSubjectInFront() {
        var recipe = Recipe()
        recipe.layers = [Self.box { $0.isBehindSubject = true }]
        recipe.layerSubject = .radial(center: CGPoint(x: 0.25, y: 0.75), width: 0.05, height: 0.1, angle: 0)
        let large = Samples.base(width: 800, height: 400) { _, _ in SIMD3(0.2, 0.3, 0.4) }.image, out = Samples.pixels(Pipeline.layers(recipe, on: large, base: Self.photo))
        #expect(abs(out[100 * 800 + 200].x - 0.2) < 0.05 && out[100 * 800 + 290].x > 0.6)
    }

    @Test func autoAndLooksIgnoreLayers() async {
        let base = Samples.base(width: 600, height: 400) { u, v in SIMD3(0.05 + 0.25 * u, 0.05 + 0.2 * v, 0.1 + 0.1 * u) }
        let analysis = await AutoAdjust.analyze(base, geometry: Geometry(), engine: Samples.engine)
        var covered = Recipe(); covered.layers = [Self.box { $0.size = 0.8; $0.x = 0.5; $0.y = 0.5; $0.content = .shape(.init(kind: .rectangle)) }]
        #expect(AutoAdjust.apply(analysis, to: covered, base: base, engine: Samples.engine).values == AutoAdjust.apply(analysis, to: Recipe(), base: base, engine: Samples.engine).values)
        let reference = Samples.base(width: 300, height: 200) { u, v in SIMD3(0.4 * u, 0.3 * v, 0.3) }
        let a = LookMatcher.match(reference, onto: base, recipe: Recipe(), name: "x", engine: Samples.engine), b = LookMatcher.match(reference, onto: base, recipe: covered, name: "x", engine: Samples.engine)
        #expect(a.apply(to: Recipe()).curves == b.apply(to: Recipe()).curves && a.apply(to: Recipe()).grading == b.apply(to: Recipe()).grading)
    }

    @Test func noticesMissingPictures() {
        let store = PictureStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        var recipe = Recipe(); recipe.layers = [Layer(.picture("ab12"))]
        #expect(recipe.missesPictures(in: store) && recipe.layerPictures == ["ab12"])
        recipe.layers[0].isHidden = true
        #expect(!recipe.missesPictures(in: store) && !Recipe().missesPictures(in: store))
    }

    /// This text is what version 7 wrote, before layers.
    @Test func opensVersion7() throws {
        let recipe = try RecipeCoder.decode(Data(#"{"version":7,"values":{"exposure":0.5},"cleaning":40}"#.utf8))
        #expect(recipe[.exposure] == 0.5 && recipe.cleaning == 40 && recipe.layers.isEmpty)
        #expect(Recipe.currentVersion == 8)
    }

    @Test func isStored() throws {
        var recipe = Recipe(); recipe.layers = [Self.box(), Layer(.text(.init(string: "Hi"))), Layer(.picture("00ff"))]
        let data = try RecipeCoder.encode(recipe)
        #expect(try RecipeCoder.decode(data) == recipe && !recipe.isIdentity && EditStep.between(Recipe(), recipe) == .layers)
    }
}
