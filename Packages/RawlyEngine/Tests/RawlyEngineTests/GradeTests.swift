import CoreImage
import Foundation
import Testing
import simd
@testable import RawlyEngine

@Suite struct GradeTests {
    /// This text is what version 2 wrote. It must open forever.
    @Test func opensStoredVersion2() throws {
        let json = #"{"version":2,"values":{},"curves":{"master":[{"x":0,"y":0.1},{"x":1,"y":1}],"red":[],"green":[],"blue":[]},"mixer":{"blue":{"hue":0,"saturation":20,"luminance":-10}},"grading":{"shadows":{"hue":200,"amount":30,"luminance":0},"midtones":{"hue":0,"amount":0,"luminance":0},"highlights":{"hue":0,"amount":0,"luminance":0},"global":{"hue":0,"amount":0,"luminance":0},"blending":50,"balance":0}}"#
        let recipe = try RecipeCoder.decode(Data(json.utf8))
        #expect(recipe.curves[.master][0].y == 0.1 && recipe.mixer[.blue].saturation == 20 && recipe.grading.shadows.hue == 200)
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    @Test func curveStaysBetweenItsPoints() {
        let points = [CurvePoint(0, 0), CurvePoint(0.3, 0.6), CurvePoint(0.5, 0.62), CurvePoint(1, 1)]
        let values = (0...200).map { Curves.evaluate(points, at: Double($0) / 200) }
        #expect(zip(values, values.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 })
        #expect(values.allSatisfy { (0...1).contains($0) } && abs(values[60] - 0.6) < 1e-9)
    }

    @Test func curveReachesThePixels() {
        let base = Samples.base(width: 32, height: 32) { _, _ in SIMD3(repeating: 0.2140411) } // 0.5 on the display
        var recipe = Recipe()
        recipe.curves[.master] = [CurvePoint(0, 0), CurvePoint(0.5, 0.75), CurvePoint(1, 1)]
        recipe.curves[.blue] = [CurvePoint(0, 0), CurvePoint(1, 0)]
        let p = Samples.pixels(Pipeline.render(base, recipe))[100]
        #expect(abs(p.x - 0.5225) < 0.004 && abs(p.y - 0.5225) < 0.004 && abs(p.z) < 0.004)
    }

    @Test func mixerChangesOnlyItsColor() {
        var recipe = Recipe()
        recipe.mixer[.blue] = MixerValue(saturation: -100)
        func change(_ color: SIMD3<Double>) -> Float {
            let base = Samples.base(width: 16, height: 16) { _, _ in color }
            return (Samples.pixels(Pipeline.render(base, recipe))[50] - Samples.pixels(base.image)[50]).max().magnitude
        }
        #expect(change([0.05, 0.15, 0.6]) > 0.03)
        #expect(change([0.6, 0.1, 0.05]) < 0.002)
        #expect(change([0.3, 0.3, 0.3]) < 0.002)
    }

    @Test func pickerFindsTheRange() {
        #expect(ColorRange.nearest(to: [0.6, 0.03, 0.02]) == .red)
        #expect(ColorRange.nearest(to: [0.05, 0.15, 0.7]) == .blue)
        #expect(ColorRange.nearest(to: [0.1, 0.5, 0.08]) == .green)
        #expect(ColorRange.nearest(to: [0.4, 0.4, 0.4]) == nil)
    }

    @Test func gradingTintsTheRightZone() {
        let base = Samples.base(width: 64, height: 16) { u, _ in SIMD3(repeating: u < 0.5 ? 0.02 : 0.8) }
        var recipe = Recipe()
        recipe.grading.shadows = GradingWheel(hue: 255, amount: 60)
        recipe.grading.blending = 0
        let p = Samples.pixels(Pipeline.render(base, recipe))
        #expect(p[8 * 64 + 10].z > p[8 * 64 + 10].x * 1.3)
        #expect(abs(p[8 * 64 + 50].z - p[8 * 64 + 50].x) < 0.01)
    }

    @Test func builtInPresetsAreComplete() {
        #expect(Set(Preset.builtIn.map(\.id)).count == Preset.builtIn.count)
        for group in Preset.Group.allCases { #expect(Preset.builtIn.filter { $0.group == group }.count >= 8) }
        for scene in AutoAdjust.Scene.allCases { #expect(AutoAdjust.looks(for: scene).count == 8) }
    }

    /// Halation glows red next to a lamp and leaves dark areas alone.
    @Test func halationGlowsRed() {
        let base = Samples.base(width: 400, height: 40) { u, _ in SIMD3(repeating: abs(u - 0.5) < 0.05 ? 1 : 0.02) }
        var recipe = Recipe()
        recipe[.halation] = 60
        let p = Samples.pixels(Pipeline.render(base, recipe))[(20 * 400)...].map { $0 }
        #expect(p[222].x > p[222].z * 1.5 && p[222].x > 0.03 && abs(p[20].x - 0.02) < 0.001)
    }

    @Test(arguments: Preset.builtIn) func presetRendersAndScales(_ preset: Preset) {
        let base = Samples.base(width: 96, height: 64)
        let before = Samples.pixels(base.image)
        func change(_ strength: Double) -> Float {
            let after = Samples.pixels(Pipeline.render(base, preset.apply(to: Recipe(), strength: strength)))
            #expect(after.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            return zip(before, after).reduce(Float(0)) { $0 + abs($1.0 - $1.1).max() } / Float(before.count)
        }
        #expect(preset.apply(to: Recipe(), strength: 0) == Recipe())
        let half = change(0.5), full = change(1)
        #expect(full > 0.002 && half < full && half > 0)
    }

    @Test(arguments: Preset.builtIn) func presetLeavesTheSurroundingsEmpty(_ preset: Preset) {
        let base = Samples.base(width: 96, height: 64)
        // Moved and shown in a larger area, like on the canvas.
        let image = Pipeline.render(base, preset.apply(to: Recipe())).transformed(by: .init(translationX: 20, y: 20))
        var out = [SIMD4<Float>](repeating: .zero, count: 140 * 110)
        Samples.engine.context.render(image, toBitmap: &out, rowBytes: 140 * 16, bounds: CGRect(x: 0, y: 0, width: 140, height: 110), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        #expect(out[5 * 140 + 5] == .zero && out[105 * 140 + 135] == .zero)
        #expect(out[55 * 140 + 60].w == 1)
    }

    @Test func presetKeepsCorrectionsAndCrop() {
        var base = Recipe()
        base[.exposure] = 0.7; base[.vibrance] = 5; base.geometry.straighten = 2
        let preset = Preset.builtIn.first { $0.id == "clean.pure" }!
        let result = preset.apply(to: base)
        #expect(result[.exposure] == 0.7 && result[.vibrance] == 13 && result.geometry.straighten == 2)
    }

    @Test func anotherPresetReplacesTheFirst() throws {
        let first = Samples.preset("film.golden-roll"), second = Preset.builtIn.first { $0.id == "cinematic.teal-dusk" }!
        var start = Recipe(), recipe: Recipe, direct: Recipe
        start[.exposure] = 0.5; start[.vibrance] = 95; start.geometry.straighten = 3
        recipe = start
        recipe.apply(first)
        // Also after storing and opening again, and at another strength.
        recipe = try RecipeCoder.decode(RecipeCoder.encode(recipe))
        recipe.setLookStrength(0.4)
        #expect(recipe.withoutLook == start)
        direct = start
        direct.apply(second); recipe.apply(second)
        #expect(recipe == direct && recipe.look?.id == second.id)
    }

    @Test func ownChangesSurviveThePreset() {
        var recipe = Recipe()
        recipe.apply(Samples.preset("film.golden-roll"))
        recipe[.contrast] = 40; recipe[.grain] = 0
        recipe.setLookStrength(0.5)
        #expect(recipe[.contrast] == 40 && recipe[.grain] == 0 && recipe[.vibrance] == 5)
        let plain = recipe.withoutLook
        #expect(plain[.contrast] == 40 && plain[.vibrance] == 0 && plain.curves.isIdentity)
    }

    @Test func autoLookCanBeRemoved() {
        var corrected = Recipe(), recipe = Recipe()
        corrected[.exposure] = 0.8
        recipe[.clarity] = 7
        recipe.apply(Samples.preset("film.golden-roll"), id: "look.x", corrected: corrected)
        #expect(recipe[.exposure] == 0.8 && recipe[.clarity] == 7)
        #expect(recipe.withoutLook[.exposure] == 0 && recipe.withoutLook[.clarity] == 7)
    }

    @Test func pasteLeavesTheCropAlone() {
        var a = Recipe(), b = Recipe()
        a[.contrast] = 30; a.geometry.straighten = 9; a.mixer[.red].hue = 5
        b[.shadows] = 10
        b.paste(a, sections: RecipeSection.look)
        #expect(b[.contrast] == 30 && b[.shadows] == 0 && b.mixer[.red].hue == 5 && b.geometry.isIdentity)
    }

    @Test func ownPresetsAreStoredOrderedAndShared() throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try PresetStore(folder: folder)
        var recipe = Recipe()
        recipe[.clarity] = 12
        let a = Preset(name: "A", recipe: recipe, sections: [.detail]), b = Preset(name: "B", recipe: recipe, sections: [.detail])
        try store.save(a); try store.save(b)
        try store.move(b.id, by: -1)
        try store.toggleFavorite(a.id)
        try store.importPreset(PresetCoder.encode(a))
        let reopened = try PresetStore(folder: folder)
        #expect(reopened.presets.map(\.name) == ["B", "A", "A"] && reopened.favorites == [a.id] && reopened.presets[1].recipe == recipe)
        try store.remove(a.id)
        #expect(try PresetStore(folder: folder).presets.count == 2)
        #expect(throws: RecipeError.self) { try PresetCoder.decode(Data("{}".utf8)) }
    }
}

@Suite struct AutoTests {
    func run(_ scale: Double, _ color: @escaping (Double, Double) -> SIMD3<Double> = Samples.scene) async -> (AutoAdjust.Analysis, Recipe, BaseImage) {
        let base = Samples.base(width: 480, height: 320) { u, v in simd_clamp(color(u, v) * scale, .zero, .one) }
        let analysis = await AutoAdjust.analyze(base, geometry: Geometry(), engine: Samples.engine)
        return (analysis, AutoAdjust.apply(analysis, to: Recipe(), base: base, engine: Samples.engine), base)
    }

    @Test func brightensAnUnderexposedPhoto() async {
        let (_, recipe, base) = await run(0.15)
        #expect(recipe[.exposure] > 0.3, "\(recipe.values)")
        let after = AutoAdjust.statistics(Samples.pixels(Pipeline.render(base, recipe)))
        #expect(after.clipped < 0.012)
    }

    @Test func neverClipsMoreThanBefore() async {
        for scale in [0.1, 0.4, 1, 1.4] {
            let (analysis, recipe, base) = await run(scale)
            let after = AutoAdjust.statistics(Samples.pixels(Pipeline.render(base, recipe)))
            #expect(after.clipped <= analysis.statistics.clipped + 0.012, "scale \(scale): \(recipe.values)")
        }
    }

    @Test func nightStaysNight() async {
        let (analysis, recipe, _) = await run(1) { u, v in hypot(u - 0.5, v - 0.4) < 0.09 ? [0.95, 0.8, 0.5] : [0.008, 0.009, 0.015] }
        #expect(analysis.isDark && analysis.scene == .night)
        #expect(recipe[.exposure] < 0.4 && recipe[.temperature] == 0, "\(recipe.values)")
    }

    @Test func removesARealColorCastOnly() async {
        let cast = await run(1) { u, v in SIMD3(1.12, 1, 0.84) * (0.05 + 0.5 * v) }.1
        #expect(cast[.temperature] < -3, "\(cast.values)")
        let evening = await run(1) { _, v in v > 0.5 ? [0.56, 0.5, 0.42] : [0.084, 0.1, 0.119] }.1
        #expect(evening[.temperature] == 0, "\(evening.values)")
    }

    @Test func snowStaysBright() async {
        let (analysis, recipe, _) = await run(1) { u, v in SIMD3(repeating: 0.62 + 0.25 * sin(u * 20) * sin(v * 20)) }
        #expect(analysis.isBright)
        #expect(recipe[.exposure] > -0.4)
    }

    @Test func oneSectionLeavesTheOthersAlone() async {
        let (analysis, _, base) = await run(0.2)
        var recipe = Recipe()
        recipe[.vibrance] = 77; recipe[.clarity] = 11
        let light = AutoAdjust.apply(analysis, to: recipe, groups: [.light], base: base, engine: Samples.engine)
        #expect(light[.vibrance] == 77 && light[.clarity] == 11 && light[.exposure] != 0)
    }

    /// Old-camera effects are parts of the photo, so preview and export show the same dust at the same place.
    @Test(arguments: [Adjustment.oldLens, .lightLeak, .dust]) func oldCameraFitsEverySize(effect: Adjustment) {
        var recipe = Recipe()
        recipe[effect] = 80
        func render(_ width: Int) -> [SIMD4<Float>] {
            let base = Samples.base(width: width, height: width * 2 / 3) { u, v in SIMD3(0.1 + 0.4 * u, 0.3, 0.2 + 0.3 * v) }
            let image = Pipeline.render(base, recipe), factor = 90 / image.extent.width
            return Samples.pixels(image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: factor < 1).cropped(to: CGRect(x: 0, y: 0, width: 90, height: 60)))
        }
        let small = render(900), large = render(1800)
        let difference = zip(small, large).reduce(0.0) { $0 + Double(abs($1.0.x - $1.1.x) + abs($1.0.y - $1.1.y) + abs($1.0.z - $1.1.z)) } / Double(small.count)
        #expect(difference < 0.012, "\(difference)")
        // It does something at all.
        let plain = Samples.pixels(Samples.base(width: 90, height: 60) { u, v in SIMD3(0.1 + 0.4 * u, 0.3, 0.2 + 0.3 * v) }.image)
        if effect != .oldLens { #expect(zip(small, plain).contains { abs($0.x - $1.x) > 0.03 }) }
    }

    @Test func colorGrainHasColor() {
        var recipe = Recipe()
        recipe[.grain] = 80
        let base = Samples.base(width: 200, height: 200) { _, _ in SIMD3(repeating: 0.2) }
        func color(_ r: Recipe) -> Float { Samples.pixels(Pipeline.render(base, r).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))).reduce(0) { $0 + abs($1.x - $1.z) } / 40000 }
        #expect(color(recipe) < 0.001)
        recipe[.grainColor] = 100
        #expect(color(recipe) > 0.01)
    }
}
