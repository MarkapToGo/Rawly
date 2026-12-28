import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct PortraitTests {
    /// An oval face with uneven skin, a shiny spot, two eyes and an open mouth. y goes up.
    static let base = Samples.base(width: 600, height: 800) { u, v in
        let x = u * 600, y = (1 - v) * 800
        guard hypot((x - 300) / 170, (y - 400) / 230) < 1 else { return SIMD3(0.12, 0.2, 0.3) }
        if hypot((x - 230) / 28, (y - 460) / 14) < 1 || hypot((x - 370) / 28, (y - 460) / 14) < 1 { return SIMD3(0.3, 0.28, 0.26) }
        if hypot((x - 300) / 50, (y - 290) / 20) < 1 { return SIMD3(0.5, 0.44, 0.3) }
        if hypot(x - 300, y - 540) < 14 { return SIMD3(0.8, 0.72, 0.66) }
        let spots = sin(x * 0.45) * sin(y * 0.45) * 0.05
        return SIMD3(0.45, 0.27, 0.19) * (1 + spots * 2)
    }

    static func oval(_ x: Double, _ y: Double, _ a: Double, _ b: Double, _ angles: ClosedRange<Double> = 0...(2 * .pi), count: Int = 20) -> [CGPoint] {
        (0..<count).map { i in
            let t = angles.lowerBound + (angles.upperBound - angles.lowerBound) * Double(i) / Double(count - 1)
            return CGPoint(x: (x + a * cos(t)) / 600, y: (y + b * sin(t)) / 800)
        }
    }

    static func portrait(skin: Double = 0, eyes: Double = 0, teeth: Double = 0, shine: Double = 0) throws -> Portrait {
        let photo = try AreaFinder.photo(base, engine: Samples.engine)
        let face = try #require(Portrait.face(contour: oval(300, 400, 165, 225, .pi...(2 * .pi)), eyes: [oval(230, 460, 28, 14), oval(370, 460, 28, 14)], brows: [],
                                              lips: oval(300, 290, 62, 30), mouth: oval(300, 290, 50, 20), size: CGSize(width: 600, height: 800), colors: SkyFinder.Small(photo)))
        var result = Portrait(faces: [face])
        result.skin = skin; result.eyes = eyes; result.teeth = teeth; result.shine = shine
        return result
    }

    static func render(_ portrait: Portrait?) -> [SIMD4<Float>] {
        var recipe = Recipe()
        recipe.portrait = portrait
        return Samples.pixels(Pipeline.render(base, recipe))
    }

    static func difference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { let d = a - b; return max(d.max(), -d.min()) }

    /// Mean and spread of the brightness in a square, y goes up.
    static func area(_ pixels: [SIMD4<Float>], _ x: Int, _ y: Int, _ r: Int = 6) -> (color: SIMD3<Float>, spread: Float) {
        var all: [SIMD3<Float>] = []
        for b in (y - r)...(y + r) { for a in (x - r)...(x + r) { let p = pixels[(799 - b) * 600 + a]; all.append(SIMD3(p.x, p.y, p.z)) } }
        let mean = all.reduce(.zero, +) / Float(all.count), light = all.map { $0.sum() / 3 }, middle = mean.sum() / 3
        return (mean, (light.map { ($0 - middle) * ($0 - middle) }.reduce(0, +) / Float(all.count)).squareRoot())
    }

    @Test func findsTheColorOfTheSkin() throws {
        let color = try Self.portrait().faces[0].color
        #expect(abs(color[0] - 0.45) < 0.05 && abs(color[1] - 0.27) < 0.04 && abs(color[2] - 0.19) < 0.04, "\(color)")
    }

    @Test func softensOnlySkin() throws {
        let old = Self.render(nil), new = Self.render(try Self.portrait(skin: 100))
        let before = Self.area(old, 220, 370, 14), after = Self.area(new, 220, 370, 14)
        #expect(after.spread < before.spread * 0.6, "\(before.spread) \(after.spread)")
        #expect(abs(after.color.x - before.color.x) < 0.02)
        for (x, y) in [(30, 30), (560, 700), (230, 460), (300, 290)] {
            let a = Self.area(old, x, y).color, b = Self.area(new, x, y).color
            #expect(Self.difference(a, b) < 0.012, "\(x) \(y) \(a) \(b)")
        }
    }

    @Test func brightensEyesAndTeeth() throws {
        let old = Self.render(nil), new = Self.render(try Self.portrait(eyes: 100, teeth: 100))
        #expect(Self.area(new, 230, 460, 4).color.y > Self.area(old, 230, 460, 4).color.y * 1.2)
        let before = Self.area(old, 300, 290, 4).color, after = Self.area(new, 300, 290, 4).color
        #expect((after.x - after.z) / after.x < (before.x - before.z) / before.x * 0.6 && after.y > before.y, "\(before) \(after)")
        #expect(Self.difference(Self.area(new, 220, 370).color, Self.area(old, 220, 370).color) < 0.01)
    }

    @Test func reducesShine() throws {
        let old = Self.area(Self.render(nil), 300, 540, 4).color, new = Self.area(Self.render(try Self.portrait(shine: 100)), 300, 540, 4).color
        #expect(new.y < old.y * 0.88 && new.y > 0.27, "\(old) \(new)")
    }

    @Test func isStoredAndSmall() throws {
        var recipe = Recipe()
        recipe.portrait = try Self.portrait(skin: 40)
        #expect(!recipe.isIdentity)
        let data = try RecipeCoder.encode(recipe)
        #expect(try RecipeCoder.decode(data) == recipe)
        #expect(data.count < 6000, "\(data.count)")
    }

    /// Checks Apple's detection with own pictures: `RAWLY_FACES=a.jpg:b.jpg`. Draws only the outlines, into `RAWLY_GALLERY`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RAWLY_FACES"] != nil)) func findsFaces() async throws {
        let values = ProcessInfo.processInfo.environment, folder = URL(filePath: try #require(values["RAWLY_GALLERY"]))
        for (i, path) in values["RAWLY_FACES"]!.split(separator: ":").enumerated() {
            let base = try Samples.engine.decode(PhotoSource(url: URL(filePath: String(path))), options: RawOptions()), size = base.image.extent.size
            let faces = try await Portrait.find(in: base, engine: Samples.engine).faces
            print("FACE", faces.count, faces[0].width, faces[0].color)
            let map = Portrait.map(faces, photo: size)
            let fitted = map.transformed(by: .init(scaleX: size.width / map.extent.width, y: size.height / map.extent.height))
            let mixed = fitted.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: base.image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0, kCIInputBrightnessKey: -0.2])])
            try Samples.engine.context.writePNGRepresentation(of: mixed.transformed(by: .init(scaleX: 3, y: 3)), to: folder.appending(path: "face\(i).png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
    }
}
