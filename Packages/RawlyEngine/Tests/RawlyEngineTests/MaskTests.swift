import CoreImage
import Foundation
import Testing
import Vision
import simd
@testable import RawlyEngine

@Suite struct MaskTests {
    private let gray = Samples.base(width: 64, height: 32) { _, _ in SIMD3(repeating: 0.2) }

    /// Mask values, first row at the top.
    private func matte(_ parts: [MaskPart], inverted: Bool = false, _ base: BaseImage? = nil) -> [Float] {
        var mask = Mask(parts: parts)
        mask.isInverted = inverted
        return Samples.pixels(MaskRenderer.matte(mask, base ?? gray)).map(\.x)
    }

    private func radial(_ mode: MaskPart.Mode = .add, x: Double = 0.5) -> MaskPart {
        var part = MaskPart(mode: mode, shape: .radial(center: CGPoint(x: x, y: 0.5), width: 0.15, height: 0.15, angle: 0))
        part.feather = 0
        return part
    }

    /// This text is what version 3 writes. It must open forever.
    @Test func opensStoredVersion3() throws {
        let json = #"{"version":3,"values":{},"masks":[{"id":"m","name":"Sky","isEnabled":true,"isInverted":false,"values":{"exposure":-1},"parts":[{"id":"p","mode":"add","isInverted":false,"feather":0,"shape":{"linear":{"from":[0.5,1],"to":[0.5,0.4]}}},{"id":"q","mode":"subtract","isInverted":false,"feather":0,"shape":{"brush":{"strokes":[{"points":[0.5,0.5,1],"radius":0.05,"hardness":0.5,"strength":1,"isErasing":false}]}}}]}]}"#
        let recipe = try RecipeCoder.decode(Data(json.utf8))
        let mask = try #require(recipe.masks.first)
        #expect(mask.name == "Sky" && mask[.exposure] == -1 && mask.parts.count == 2 && mask.parts[1].mode == .subtract)
        #expect(mask.parts[0].shape == .linear(from: CGPoint(x: 0.5, y: 1), to: CGPoint(x: 0.5, y: 0.4)))
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    @Test func version2StillOpens() throws {
        let recipe = try RecipeCoder.decode(Data(#"{"version":2,"values":{"exposure":1}}"#.utf8))
        #expect(recipe[.exposure] == 1 && recipe.masks.isEmpty)
    }

    @Test func changesOnlyTheMaskedArea() {
        var recipe = Recipe(), mask = Mask(parts: [radial()])
        mask[.exposure] = 1
        recipe.masks = [mask]
        let p = Samples.pixels(Pipeline.render(gray, recipe))
        #expect(abs(p[16 * 64 + 32].x - 0.4) < 0.01)
        #expect(abs(p[16 * 64 + 2].x - 0.2) < 0.001)
    }

    /// A mask over the whole photo must do the same as the normal sliders.
    @Test(arguments: [[Adjustment.exposure: 0.7], [.shadows: 60, .contrast: 30], [.clarity: 50, .dehaze: 30], [.saturation: 40, .vibrance: -20], [.temperature: 30, .tint: -20], [.texture: 60, .sharpening: 50], [.noiseLuminance: 50, .noiseColor: 50], [.whites: 40, .blacks: -30, .highlights: -50, .brilliance: 30]])
    func fullMaskMatchesTheSliders(_ values: [Adjustment: Double]) {
        let base = Samples.base(width: 96, height: 64)
        var plain = Recipe(), masked = Recipe(), mask = Mask(parts: [MaskPart(shape: .luminance(low: 0, high: 1))])
        for (a, v) in values { plain[a] = v; mask[a] = v }
        masked.masks = [mask]
        let a = Samples.pixels(Pipeline.render(base, plain)), b = Samples.pixels(Pipeline.render(base, masked))
        let worst = zip(a, b).map { simd_reduce_max(simd_abs($0 - $1)) }.max()!
        #expect(worst < 0.004, "\(worst)")
    }

    @Test func overlappingMasksAdd() {
        var recipe = Recipe(), one = Mask(parts: [radial()]), two = Mask(parts: [radial(x: 0.4)])
        one[.exposure] = 0.5; two[.exposure] = 0.5; two[.temperature] = 0
        recipe.masks = [one, two]
        let p = Samples.pixels(Pipeline.render(gray, recipe))
        #expect(abs(p[16 * 64 + 29].x - 0.4) < 0.01 && abs(p[16 * 64 + 38].x - 0.2828) < 0.01)
    }

    @Test func maskWithoutChangesLeavesThePhotoAlone() {
        var recipe = Recipe(), off = Mask(parts: [radial()])
        off[.exposure] = 2
        off.isEnabled = false
        recipe.masks = [Mask(parts: [radial()]), off]
        #expect(Samples.pixels(Pipeline.render(gray, recipe)) == Samples.pixels(Pipeline.render(gray, Recipe())))
    }

    /// The canvas also reads pixels around the photo. They must stay empty.
    @Test func surroundingsStayEmpty() {
        var recipe = Recipe(), mask = Mask(parts: [MaskPart(shape: .linear(from: CGPoint(x: 0.5, y: 0.6), to: CGPoint(x: 0.5, y: 0.3)))])
        mask[.blacks] = 80
        recipe.masks = [mask]
        let image = Pipeline.render(gray, recipe, .init(overlay: mask.id)).transformed(by: .init(translationX: 8, y: 8))
        let frame = image.composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 48)))
        let p = Samples.pixels(frame.cropped(to: CGRect(x: 0, y: 0, width: 80, height: 48)))
        #expect(p[2 * 80 + 40].x < 0.001 && p[20 * 80 + 2].x < 0.001 && p[20 * 80 + 40].x > 0.1)
    }

    @Test func partsCombine() {
        let left = 16 * 64 + 18, middle = 16 * 64 + 25, right = 16 * 64 + 32
        let first = radial(x: 0.3)
        let add = matte([first, radial(.add)]), subtract = matte([first, radial(.subtract)]), intersect = matte([first, radial(.intersect)])
        #expect(add[left] == 1 && add[middle] == 1 && add[right] == 1)
        #expect(subtract[left] == 1 && subtract[middle] == 0 && subtract[right] == 0)
        #expect(intersect[left] == 0 && intersect[middle] == 1 && intersect[right] == 0)
        let inverted = matte([first], inverted: true)
        #expect(inverted[left] == 0 && inverted[right] == 1)
    }

    @Test func linearGradientFades() {
        let m = matte([MaskPart(shape: .linear(from: CGPoint(x: 0.5, y: 1), to: CGPoint(x: 0.5, y: 0)))])
        #expect(m[32] > 0.99 && m[31 * 64 + 32] < 0.01 && abs(m[16 * 64 + 32] - 0.5) < 0.05)
    }

    @Test func rangesFollowThePhoto() {
        let base = Samples.base(width: 64, height: 16) { u, _ in u < 0.5 ? SIMD3(0.6, 0.05, 0.04) : SIMD3(repeating: 0.01) }
        let bright = matte([MaskPart(shape: .luminance(low: 0.45, high: 1))], base)
        #expect(bright[8 * 64 + 10] > 0.99 && bright[8 * 64 + 50] < 0.01)
        let lab = Oklab.from(SIMD3(0.6, 0.05, 0.04))
        let red = matte([MaskPart(shape: .color(l: lab.x, a: lab.y, b: lab.z, tolerance: 20))], base)
        #expect(red[8 * 64 + 10] > 0.99 && red[8 * 64 + 50] < 0.01)
    }

    @Test func brushPaintsErasesAndContinues() {
        var stroke = BrushStroke(radius: 0.1, hardness: 0.8)
        stroke.add(CGPoint(x: 0.2, y: 0.75))
        func part(_ strokes: [BrushStroke]) -> MaskPart { MaskPart(shape: .brush(strokes: strokes)) }
        let dot = matte([part([stroke])])
        // Three quarters up is row 8 from the top.
        #expect(dot[8 * 64 + 13] > 0.95 && dot[8 * 64 + 51] == 0 && dot[24 * 64 + 13] == 0)
        // Painted step by step or at once must look the same.
        for x in stride(from: 0.25, through: 0.8, by: 0.05) { stroke.add(CGPoint(x: x, y: 0.75)); _ = matte([part([stroke])]) }
        let stepwise = matte([part([stroke])])
        let fresh = Samples.pixels(BrushRaster().image([stroke], aspect: gray.fullSize)).map(\.x)
        let kept = Samples.pixels(BrushRaster.shared.image([stroke], aspect: gray.fullSize)).map(\.x)
        #expect(fresh == kept && stepwise[8 * 64 + 51] > 0.95)
        var eraser = BrushStroke(radius: 0.1, hardness: 0.8, isErasing: true)
        eraser.add(CGPoint(x: 0.2, y: 0.75))
        let erased = matte([part([stroke, eraser])])
        #expect(erased[8 * 64 + 13] < 0.05 && erased[8 * 64 + 51] > 0.95)
        // Undo takes the eraser away again.
        #expect(matte([part([stroke])]) == stepwise)
    }

    @Test func areaKeepsItsOrientation() throws {
        // White top half.
        let pixels = [UInt8](repeating: 255, count: 64 * 16) + [UInt8](repeating: 0, count: 64 * 16)
        let data = try #require(MaskRenderer.encode(pixels, width: 64, height: 32))
        let m = matte([MaskPart(shape: .area(kind: .subject, point: nil, image: data))])
        #expect(m[4 * 64 + 32] == 1 && m[28 * 64 + 32] == 0)
    }

    @Test func previewAndExportAgree() {
        func make(_ size: Int) -> BaseImage {
            let b = Samples.base(width: size, height: size) { u, v in SIMD3(0.1 + 0.4 * u, 0.2 + 0.2 * v, 0.3) }
            return BaseImage(image: b.image, scale: CGFloat(size) / 512, fullSize: CGSize(width: 512, height: 512), headroom: 1)
        }
        var stroke = BrushStroke(radius: 0.15, hardness: 0.2)
        stroke.add(CGPoint(x: 0.3, y: 0.3)); stroke.add(CGPoint(x: 0.7, y: 0.6))
        var recipe = Recipe(), mask = Mask(parts: [MaskPart(shape: .radial(center: CGPoint(x: 0.5, y: 0.5), width: 0.3, height: 0.2, angle: 30)), MaskPart(shape: .brush(strokes: [stroke]))])
        mask[.exposure] = 1
        recipe.masks = [mask]
        let large = Samples.pixels(Pipeline.render(make(512), recipe)), small = Samples.pixels(Pipeline.render(make(128), recipe))
        var worst: Float = 0
        for y in stride(from: 4, to: 124, by: 5) { for x in stride(from: 4, to: 124, by: 5) {
            worst = max(worst, abs(large[(y * 4 + 2) * 512 + x * 4 + 2].x - small[y * 128 + x].x))
        } }
        #expect(worst < 0.03, "\(worst)")
    }

    /// The models need a real photo: `RAWLY_AREA=<photo> swift test --filter findsAreas`. Writes the masks next to it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RAWLY_AREA"] != nil))
    func findsAreas() async throws {
        let url = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_AREA"]!)
        let base = try Samples.engine.decode(PhotoSource(url: url), options: RawOptions(), longEdge: 2200)
        for kind in [MaskShape.Area.subject, .person] {
            let start = ContinuousClock.now
            do {
                guard case .area(_, _, let data) = try await AreaFinder.find(kind, in: base, engine: Samples.engine) else { continue }
                print("AREA", kind, ContinuousClock.now - start, data.count)
                try data.write(to: url.deletingPathExtension().appendingPathExtension("\(kind).png"))
            } catch { print("AREA", kind, ContinuousClock.now - start, error) }
        }
        print("AREA object model:", await GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5)).assetStatus)
    }

    @Test func pasteLeavesMasksOut() {
        var source = Recipe(), target = Recipe()
        source[.exposure] = 1
        source.masks = [Mask(parts: [radial()])]
        target.paste(source, sections: RecipeSection.look)
        #expect(target.masks.isEmpty && target[.exposure] == 1)
        target.paste(source, sections: [.masks])
        #expect(target.masks == source.masks)
    }

    @Test func geometryPointsGoBothWays() {
        var g = Geometry()
        g.straighten = 7; g.perspectiveVertical = 20; g.quarterTurns = 1; g.crop = CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.7)
        let plan = GeometryPlan(g, source: CGSize(width: 400, height: 300))
        let p = plan.resultPoint(forSource: plan.sourcePoint(forResult: CGPoint(x: 60, y: 90)))
        #expect(abs(p.x - 60) < 1e-6 && abs(p.y - 90) < 1e-6)
    }
}
