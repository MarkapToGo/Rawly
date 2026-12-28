import CoreGraphics
import Foundation
import Testing
@testable import RawlyEngine

@Suite struct BetterPhotoTests {
    let frame = CGSize(width: 4000, height: 3000)
    func ratio(_ r: CGRect, _ f: CGSize) -> Double { r.width * f.width / (r.height * f.height) }
    let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Attention sees the middle of a church. No suggestion may cut off its tower.
    @Test func keepsTowersWhole() throws {
        let church = Samples.base(width: 800, height: 600) { u, v in
            let isTower = u > 0.48 && u < 0.54 && v > 0.12, isNave = u > 0.35 && u < 0.65 && v > 0.45
            return isTower || isNave || v > 0.8 ? SIMD3(0.35, 0.25, 0.15) : SIMD3(0.3, 0.5, 0.9 - 0.3 * v)
        }
        let photo = try #require(SkyFinder.Small(try AreaFinder.photo(church, engine: .shared)))
        let seen = Composer.Subject(kind: .thing, box: CGRect(x: 0.38, y: 0.4, width: 0.24, height: 0.35), focus: CGPoint(x: 0.5, y: 0.57))
        #expect(abs(try #require(Composer.skyline(photo, seen.box)?.min()) - 0.12) < 0.02)
        for subjects in [[seen], []] {
            let crops = Composer.crops(Composer.whole(subjects, photo), frame: CGSize(width: 800, height: 600), format: .auto)
            #expect(!crops.isEmpty && crops.allSatisfy { $0.minY <= 0.12 && $0.minX < 0.48 && $0.maxX > 0.54 }, "\(crops)")
        }
        // People and photos without sky stay as they are.
        let person = Composer.Subject(kind: .body, box: seen.box, focus: seen.focus)
        #expect(Composer.whole([person], photo) == [person])
    }

    @Test func wideFormatsHaveTheirShape() throws {
        for format in [CropFormat.scope, .wide, .hd] {
            for size in [frame, CGSize(width: 3000, height: 4000), CGSize(width: 6000, height: 2000)] {
                let crop = try #require(Composer.crop([], frame: size, format: format))
                #expect(abs(ratio(crop, size) - format.ratio!) < 0.01)
                #expect(unit.insetBy(dx: -1e-9, dy: -1e-9).contains(crop))
            }
        }
        #expect(Composer.crop([], frame: frame, format: .keep) == nil)
    }

    @Test(arguments: [0.1, 0.3, 0.5, 0.7, 0.85], [0.12, 0.35, 0.6, 0.85]) func facesAreNeverCut(x: Double, y: Double) throws {
        let face = CGRect(x: x - 0.04, y: y - 0.06, width: 0.08, height: 0.12)
        let subjects = Composer.subjects(faces: [face], bodies: [], animals: [], things: [])
        let crop = try #require(Composer.crop(subjects, frame: frame, format: .auto))
        #expect(crop.insetBy(dx: -1e-6, dy: -1e-6).contains(subjects[0].box))
        // The eyes lie in the upper half as far as the photo allows it.
        if y < 0.7, y > 0.3 { #expect((face.midY - crop.minY) / crop.height < 0.5) }
    }

    @Test func aLargeSubjectKeepsTheWholePhoto() {
        let face = CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)
        #expect(Composer.crop(Composer.subjects(faces: [face], bodies: [], animals: [], things: []), frame: frame, format: .auto) == nil)
        // An animal is not cut either.
        #expect(Composer.crop(Composer.subjects(faces: [], bodies: [], animals: [CGRect(x: 0, y: 0, width: 1, height: 1)], things: []), frame: frame, format: .auto) == nil)
    }

    @Test func oneTapUsesNormalSettings() async throws {
        let base = Samples.base(width: 640, height: 480), analysis = await BetterPhoto.analyze(base, geometry: Geometry(), engine: Samples.engine)
        let looks = BetterPhoto.looks(for: analysis)
        #expect(looks.count == 5)
        let corrected = BetterPhoto.corrected(analysis, Recipe(), base: base, engine: Samples.engine)
        var options = BetterPhoto.Options()
        options.look = looks[0].id
        let first = BetterPhoto.apply(options, analysis, corrected: corrected, to: Recipe(), source: base.image.extent.size)
        #expect(first.look?.id == looks[0].id && first.geometry.crop != unit)
        // A second tap gives the same result and does not add a second mask.
        #expect(BetterPhoto.apply(options, analysis, corrected: corrected, to: first, source: base.image.extent.size).masks.count == first.masks.count)
        options.format = .keep
        var own = Recipe()
        own.geometry.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5)
        own[.sharpening] = 40
        let kept = BetterPhoto.apply(options, analysis, corrected: corrected, to: own, source: base.image.extent.size)
        #expect(kept.geometry == own.geometry && kept[.sharpening] == 40)
    }

    @Test func everySceneHasFiveLooks() {
        for scene in AutoAdjust.Scene.allCases { for isDark in [false, true] {
            let auto = AutoAdjust.Analysis(scene: scene, statistics: .init(), face: nil, isDark: isDark, isBright: false, isEvening: false)
            #expect(BetterPhoto.looks(for: .init(auto: auto, finding: .init(subjects: [], straighten: 0))).count == 5)
        } }
    }

    /// The light has to sit on the subject, also in turned photos.
    @Test(arguments: 0..<4) func lightFollowsTheSubject(turns: Int) throws {
        let source = CGSize(width: 600, height: 400), base = Samples.base(width: 600, height: 400) { _, _ in SIMD3(repeating: 0.3) }
        var recipe = Recipe()
        recipe.geometry.quarterTurns = turns
        let subject = Composer.Subject(kind: .thing, box: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), focus: CGPoint(x: 0.2, y: 0.2))
        let auto = AutoAdjust.Analysis(scene: .general, statistics: .init(), face: nil, isDark: false, isBright: false, isEvening: false)
        var options = BetterPhoto.Options()
        options.format = .keep
        let result = BetterPhoto.apply(options, .init(auto: auto, finding: .init(subjects: [subject], straighten: 0)), corrected: recipe, to: recipe, source: source)
        let image = Pipeline.render(base, result), size = image.extent.size, pixels = Samples.pixels(image)
        func value(_ x: Double, _ y: Double) -> Float { pixels[Int(y * size.height) * Int(size.width) + Int(x * size.width)].y }
        #expect(value(0.2, 0.2) > value(0.9, 0.9) * 1.15)
    }

    @Test func otherCropsKeepTheSubjectToo() {
        let face = CGRect(x: 0.42, y: 0.35, width: 0.08, height: 0.12)
        let subjects = Composer.subjects(faces: [face], bodies: [], animals: [], things: [])
        let crops = Composer.crops(subjects, frame: frame, format: .auto)
        #expect(crops.count >= 3)
        for crop in crops {
            #expect(crop.insetBy(dx: -1e-6, dy: -1e-6).contains(subjects[0].box) && unit.insetBy(dx: -1e-9, dy: -1e-9).contains(crop))
            #expect(abs(ratio(crop, frame) - ratio(crops[0], frame)) < 0.01)
        }
    }

    /// Somebody who walks through the picture stays in it.
    @Test func videoCropKeepsAMovingPerson() throws {
        let findings = [0.2, 0.4, 0.6].map { x in Composer.Finding(subjects: Composer.subjects(faces: [CGRect(x: x, y: 0.3, width: 0.05, height: 0.08)], bodies: [], animals: [], things: []), straighten: 0) }
        let all = Composer.combined(findings + [Composer.Finding(subjects: [], straighten: 2)])
        let crop = try #require(Composer.crop(all.subjects, frame: CGSize(width: 3840, height: 2160), format: .scope))
        for finding in findings { #expect(crop.insetBy(dx: -1e-6, dy: -1e-6).contains(finding.subjects[0].box)) }
        #expect(all.straighten == 0)
    }

    @Test func outlineKnowsItsPlace() throws {
        var pixels = [UInt8](repeating: 0, count: 200 * 100)
        for y in 10..<30 { for x in 100..<150 { pixels[y * 200 + x] = 255 } }
        let data = try #require(MaskRenderer.encode(pixels, width: 200, height: 100))
        let box = try #require(AreaFinder.bounds(of: .area(kind: .subject, point: nil, image: data)))
        #expect(abs(box.minX - 0.5) < 0.02 && abs(box.maxX - 0.75) < 0.02)
        // The encoded picture starts at the top.
        #expect(abs(box.minY - 0.7) < 0.02 && abs(box.maxY - 0.9) < 0.02)
    }

    /// A city at the lower border below an empty sky: no suggestion may show the sky alone.
    @Test func neverShowsOnlySky() {
        let city = Composer.Subject(kind: .thing, box: CGRect(x: 0.02, y: 0.44, width: 0.92, height: 0.56), focus: CGPoint(x: 0.48, y: 0.72))
        let crops = Composer.crops([city], frame: CGSize(width: 4, height: 3), format: .auto)
        #expect(!crops.isEmpty && crops.allSatisfy { $0.maxY > 0.7 }, "\(crops)")
    }

    @Test func passersByAreNoSubject() {
        let church = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let back = CGRect(x: 0, y: 0.6, width: 0.2, height: 0.4), alone = CGRect(x: 0.4, y: 0.3, width: 0.2, height: 0.6)
        #expect(Composer.subjects(faces: [], bodies: [back], animals: [], things: [church]).first?.kind == .thing)
        #expect(Composer.subjects(faces: [], bodies: [alone], animals: [], things: [church]).first?.kind == .body)
    }

    @Test func otherCropsNeverCutWhatFits() {
        let duck = CGRect(x: 0.37, y: 0.1, width: 0.38, height: 0.65)
        let crops = Composer.crops([.init(kind: .thing, box: duck, focus: CGPoint(x: 0.56, y: 0.42))], frame: CGSize(width: 4, height: 3), format: .auto)
        #expect(crops.count > 1)
        for crop in crops where crop.width >= duck.width && crop.height >= duck.height {
            let seen = crop.intersection(duck)
            #expect(seen.width * seen.height >= 0.93 * duck.width * duck.height, "\(crop)")
        }
    }

    @Test func withoutASubjectLittleIsCutOff() throws {
        let first = try #require(Composer.crops([], frame: CGSize(width: 4, height: 3), format: .auto).first)
        #expect(first.width == 1 && first.height > 0.85)
        for shape in [16.0 / 9, 2.39, 4] {
            let wide = try #require(Composer.crops([], frame: CGSize(width: shape, height: 1), format: .auto).first)
            #expect(wide.width > 0.99 && wide.height > 0.9, "\(shape): \(wide)")
        }
    }

    /// Attention goes to a bright cloud above a church: the spire counts, the cloud does not.
    @Test func keepsASpireBelowClouds() throws {
        let photo = Samples.base(width: 800, height: 600) { u, v in
            if u > 0.6 && u < 0.64 && v > 0.27 || v > 0.52 { return SIMD3(0.3, 0.2, 0.12) }
            return u > 0.3 && u < 0.45 && v > 0.1 && v < 0.2 ? SIMD3(0.95, 0.95, 0.95) : SIMD3(0.15, 0.3, 0.7)
        }
        let small = try #require(SkyFinder.Small(try AreaFinder.photo(photo, engine: .shared)))
        let cloud = Composer.Subject(kind: .thing, box: CGRect(x: 0.1, y: 0.08, width: 0.8, height: 0.5), focus: CGPoint(x: 0.4, y: 0.2))
        let top = try #require(Composer.whole([cloud], small).first?.top)
        #expect(top > 0.2 && top < 0.28, "\(top)")
    }
}
