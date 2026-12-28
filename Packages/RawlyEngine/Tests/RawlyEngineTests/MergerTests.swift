import CoreImage
import Foundation
@testable import RawlyEngine
import simd
import Testing

@Suite struct MergerTests {
    /// A wide scene full of different things, so every place can be recognized. y goes down.
    static let scene: CIImage = {
        func cell(_ x: Double, _ y: Double) -> Double { let v = sin(x * 127.1 + y * 311.7) * 43758.5453; return v - v.rounded(.down) }
        return Samples.base(width: 1800, height: 700) { u, v in
            var c = SIMD3(0.12 + 0.25 * (1 - v), 0.15 + 0.2 * (1 - v), 0.2 + 0.3 * (1 - v))
            for (size, strength) in [(140.0, 0.5), (47, 0.35), (19, 0.25)] {
                let x = (u * 1800 / size).rounded(.down), y = (v * 700 / size).rounded(.down)
                c *= 1 - strength * cell(x + size, y)
            }
            return c
        }.image
    }()

    static let scenePixels = Samples.pixels(scene)

    /// What a camera sees that is turned by `angle` (radians): the scene lies on a cylinder around it.
    static func view(_ angle: Double, gain: Double = 1, tilt: Double = 0) -> BaseImage {
        let w = 600, h = 450, focal = 26.0 / 36 * 600, engine = Samples.engine
        let scene = Self.scenePixels
        return Samples.base(width: w, height: h) { u, v in
            var x = (u - 0.5) * Double(w), y = (v - 0.5) * Double(h)
            (x, y) = (x * cos(tilt) - y * sin(tilt), x * sin(tilt) + y * cos(tilt))
            let a = atan(x / focal), sx = 900 + (a + angle) * focal, sy = 350 + y * cos(a)
            let ix = min(max(Int(sx), 0), 1798), iy = min(max(Int(sy), 0), 698), fx = sx - Double(ix), fy = sy - Double(iy)
            func p(_ dx: Int, _ dy: Int) -> SIMD3<Double> { let q = scene[(iy + dy) * 1800 + ix + dx]; return SIMD3(Double(q.x), Double(q.y), Double(q.z)) }
            return (p(0, 0) * (1 - fx) * (1 - fy) + p(1, 0) * fx * (1 - fy) + p(0, 1) * (1 - fx) * fy + p(1, 1) * fx * fy) * gain
        }.with(engine)
    }

    @Test func findsMoves() {
        let engine = Samples.engine, a = Self.scene.cropped(to: CGRect(x: 100, y: 50, width: 800, height: 600)), b = Self.scene.cropped(to: CGRect(x: 380, y: 80, width: 800, height: 600)).applyingFilter("CIExposureAdjust", parameters: ["inputEV": -1.5])
        let move = Aligner.move(Aligner.gray(a, width: 512, engine: engine), Aligner.gray(b, width: 512, engine: engine), reach: (0.85, 0.2))
        #expect(abs(move.x * 800 - 280) < 1.5 && abs(move.y * 800 + 30) < 1.5 && move.likeness > 0.8, "\(move)")
    }

    @Test func joinsAPanorama() throws {
        let views = [-0.75, -0.25, 0.25, 0.75].enumerated().map { Self.view($1, gain: [1, 0.8, 1.15, 0.95][$0]) }
        let result = try Merger.panorama(views, focalLength: 26, engine: Samples.engine)
        // Four views of 69 degrees, each turned by 29 degrees: about 1.5 + 1.2 radians wide.
        #expect(result.image.extent.width > 1000 && result.image.extent.width < 1200 && result.image.extent.height > 300, "\(result.image.extent)")
        let pixels = Samples.pixels(result.image)
        #expect(pixels.allSatisfy { $0.w > 0.99 && $0.x.isFinite })
        // It has to look like the scene again.
        let scene = Aligner.gray(Self.scene.cropped(to: CGRect(x: 0, y: 0, width: 1800, height: 700)), width: 900, engine: Samples.engine)
        let found = Aligner.gray(result.image, width: Int(result.image.extent.width / 2), engine: Samples.engine)
        let best = (0..<(900 - found.width)).flatMap { x in (0..<max(350 - found.height, 1)).map { Aligner.likeness(scene, found, x, $0, minimum: 0, step: 3) } }.max()!
        #expect(best > 0.9, "\(best)")
    }

    @Test func joinsUprightPhotosOnTopOfEachOther() throws {
        let views = [-0.25, 0.25].map { angle -> BaseImage in
            let image = Self.view(angle).image.oriented(.left), moved = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
            return BaseImage(image: Samples.engine.stored(moved)!, scale: 1, fullSize: moved.extent.size, headroom: 1)
        }
        let size = try Merger.panorama(views, focalLength: 26, engine: Samples.engine).image.extent.size
        #expect(size.height > size.width * 1.4, "\(size)")
    }

    @Test func refusesUnrelatedPhotos() {
        let other = Samples.base(width: 600, height: 450) { u, v in SIMD3(repeating: 0.2 + 0.1 * sin(u * 70) * cos(v * 50)) }
        #expect(throws: Merger.Failure.self) { try Merger.panorama([Self.view(0), other], focalLength: 26, engine: Samples.engine) }
        #expect(throws: Merger.Failure.self) { try Merger.exposures([Self.view(0), other], engine: Samples.engine) }
    }

    /// Two stops darker and brighter, burnt out at 1, moved and slightly turned.
    @Test func mergesExposures() throws {
        func shot(_ stops: Double, _ angle: Double, _ tilt: Double) -> BaseImage {
            let view = Self.view(angle, gain: 4 * pow(2, stops), tilt: tilt)
            return BaseImage(image: Samples.engine.stored(view.image.applyingFilter("CIColorClamp"))!, scale: 1, fullSize: view.fullSize, headroom: 1)
        }
        let result = try Merger.exposures([shot(-2, 0.01, 0.004), shot(0, 0, 0), shot(1.5, -0.012, -0.003)], engine: Samples.engine)
        #expect(result.headroom > 1.2)
        let merged = Samples.pixels(result.image), truth = Samples.pixels(Self.view(0, gain: 4).image)
        var error = 0.0, burnt = 0.0, count = 0.0, burntCount = 0.0
        for y in 40..<410 { for x in 40..<560 {
            let a = Double(merged[y * 600 + x].y), b = Double(truth[y * 600 + x].y), e = abs(log2(max(a, 0.001) / max(b, 0.001)))
            if b > 1.05 { burnt += e; burntCount += 1 } else { error += e; count += 1 }
        } }
        #expect(burntCount > 500 && burnt / burntCount < 0.25, "\(burnt / burntCount) \(burntCount)")
        #expect(error / count < 0.12, "\(error / count)")
    }

    @Test func averagesNoise() throws {
        let clean = Self.view(0), shots = (0..<4).map { shot -> BaseImage in
            var random = SystemRandomNumberGenerator()
            let noisy = Samples.pixels(clean.image).map { p in SIMD4<Float>(p.x + .random(in: -0.03...0.03, using: &random), p.y + .random(in: -0.03...0.03, using: &random), p.z + .random(in: -0.03...0.03, using: &random), 1) }
            return BaseImage(image: Samples.engine.stored(CIImage(bitmapData: noisy.withUnsafeBytes { Data($0) }, bytesPerRow: 600 * 16, size: CGSize(width: 600, height: 450), format: .RGBAf, colorSpace: Pipeline.workingSpace))!, scale: 1, fullSize: clean.fullSize, headroom: 1)
        }
        let truth = Samples.pixels(clean.image)
        func error(_ base: BaseImage) -> Float { let p = Samples.pixels(base.image); var sum: Float = 0; for i in p.indices { sum += pow(p[i].y - truth[i].y, 2) }; return (sum / Float(p.count)).squareRoot() }
        let one = error(shots[0]), all = error(try Merger.exposures(shots, engine: Samples.engine))
        #expect(all < one * 0.65, "\(one) \(all)")
    }

    @Test func cutsTheEmptyBorder() {
        let image = CIImage(color: .white).cropped(to: CGRect(x: 100, y: 50, width: 600, height: 300)).composited(over: CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 800, height: 400)))
        let r = Merger.inside(image, Samples.engine)
        #expect(abs(r.minX - 100) < 7 && abs(r.minY - 50) < 7 && abs(r.width - 600) < 14 && abs(r.height - 300) < 14, "\(r)")
    }
}

private extension BaseImage {
    func with(_ engine: RenderEngine) -> BaseImage { BaseImage(image: engine.stored(image)!, scale: 1, fullSize: fullSize, headroom: headroom) }
}
