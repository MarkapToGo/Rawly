import AVFoundation
import CoreImage
@testable import RawlyEngine
import Testing

@Suite struct MotionTests {
    /// A window that moves over a wide scene. `place` gives its middle in pixels and its angle for every frame.
    static func movie(in folder: URL, frames: Int, turned: Bool = false, place: (Int) -> (x: Double, y: Double, angle: Double)) async throws -> URL {
        let url = folder.appending(path: "in.mov"), writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 640, AVVideoHeightKey: 384])
        if turned { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            let p = place(i)
            let image = MergerTests.scene.clampedToExtent().transformed(by: CGAffineTransform(translationX: -p.x, y: -p.y).concatenating(.init(rotationAngle: -p.angle)).concatenating(.init(translationX: 320, y: 192)))
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 640, 384, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            nonisolated(unsafe) let frame = try #require(buffer)
            Samples.engine.context.render(image, to: frame, bounds: CGRect(x: 0, y: 0, width: 640, height: 384), colorSpace: CGColorSpace(name: CGColorSpace.itur_709)!)
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: frame), with: CMTime(value: CMTimeValue(i), timescale: 30))
        }
        receiver.finish()
        await writer.finishWriting()
        return url
    }

    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func frame(_ source: VideoSource, _ time: Double) async throws -> CIImage {
        let generator = AVAssetImageGenerator(asset: source.asset)
        (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = (.zero, .zero)
        return CIImage(cgImage: try await generator.image(at: CMTime(seconds: time + 0.001, preferredTimescale: 60000)).image)
    }

    /// Calm pan to the right with a trembling hand.
    static func hand(_ i: Int) -> (x: Double, y: Double, angle: Double) {
        let t = Double(i)
        return (600 + 2 * t + 7 * sin(t * 1.7) + 4 * sin(t * 0.9 + 1), 350 + 6 * cos(t * 1.3) + 3 * sin(t * 2.3), 0.012 * sin(t * 1.1))
    }

    /// How much the way changes its speed, in pixels per frame.
    static func shake(_ path: CameraPath) -> Double {
        let p = path.places
        return (1..<(p.count - 1)).map { hypot(p[$0 - 1].x - 2 * p[$0].x + p[$0 + 1].x, p[$0 - 1].y - 2 * p[$0].y + p[$0 + 1].y) * 640 }.reduce(0, +) / Double(p.count - 2)
    }

    @Test(arguments: [false, true]) func calmsTheCamera(turned: Bool) async throws {
        let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await VideoSource(asset: AVURLAsset(url: Self.movie(in: folder, frames: 45, turned: turned, place: Self.hand)))
        let path = try await Stabilizer.analyze(source, engine: Samples.engine)
        #expect(path.places.count == 45 && path.cuts.isEmpty)
        if !turned {
            for i in 1..<45 {
                let a = Self.hand(i - 1), b = Self.hand(i), dx = (path.places[i].x - path.places[i - 1].x) * 640, dy = (path.places[i].y - path.places[i - 1].y) * 640
                #expect(abs(dx - (b.x - a.x)) < 0.6 && abs(dy - (b.y - a.y)) < 0.6, "\(i): \(dx) \(dy) \(b.x - a.x) \(b.y - a.y)")
            }
        }
        var recipe = Recipe(); recipe.motion = Motion(); recipe.motion!.stabilization = 60
        let out = folder.appending(path: "out.mov")
        try await VideoRenderer.export(source, recipe: recipe, to: out)
        let calm = try await VideoSource(asset: AVURLAsset(url: out)), after = try await Stabilizer.analyze(calm, engine: Samples.engine)
        #expect(calm.size == source.size)
        #expect(Self.shake(after) < Self.shake(path) * 0.25, "\(Self.shake(path)) \(Self.shake(after))")
        // The pan itself stays.
        #expect(abs(after.places.last!.x) + abs(after.places.last!.y) > 0.08)
    }

    @Test func findsCuts() async throws {
        let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await VideoSource(asset: AVURLAsset(url: Self.movie(in: folder, frames: 20) { $0 < 9 ? (450, 350, 0) : (1350, 330, 0) }))
        #expect(try await Stabilizer.analyze(source, engine: Samples.engine).cuts == [9])
    }

    @Test func neverShowsTheBorder() {
        var path = CameraPath(); path.aspect = 0.5625
        for i in 0..<90 { path.times.append(Double(i) / 30); path.places.append(.init(x: 0.09 * sin(Double(i) * 0.8), y: 0.06 * cos(Double(i) * 0.7), angle: 0.03 * sin(Double(i)))) }
        for strength in [10.0, 50, 100] {
            let plan = path.plan(strength: strength)
            #expect(plan.zoom <= 1.25 + 1e-9)
            for m in plan.moves { for c in [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)] {
                // A corner of the result, back in the frame.
                let x = c.0 / plan.zoom - m.x, y = c.1 * path.aspect / plan.zoom - m.y, u = x * cos(m.angle) + y * sin(m.angle), v = -x * sin(m.angle) + y * cos(m.angle)
                #expect(abs(u) <= 0.5 && abs(v) <= path.aspect / 2, "\(strength) \(u) \(v)")
            } }
        }
    }

    @Test func countsNewFrames() {
        #expect(SlowMotion.parts(rate: 30, speed: 0.5) == 2)
        #expect(SlowMotion.parts(rate: 30, speed: 0.25) == 4)
        #expect(SlowMotion.parts(rate: 120, speed: 0.25) == 1)
        #expect(SlowMotion.parts(rate: 60, speed: 0.25) == 2)
        #expect(SlowMotion.parts(rate: 30, speed: 2) == 1)
        #expect(SlowMotion.parts(rate: 24, speed: 0.5) == 2)
    }

    @Test(arguments: [0.5, 2, 4]) func changesTheSpeed(speed: Double) async throws {
        let folder = try Self.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let source = try await VideoSource(asset: AVURLAsset(url: Self.movie(in: folder, frames: 30) { (500 + 8 * Double($0), 350, 0) }))
        var recipe = Recipe(); recipe.motion = Motion(); recipe.motion!.speed = speed; recipe.clip = ClipRange(start: 0.2, end: 0.8)
        let out = folder.appending(path: "out.mov")
        try await VideoRenderer.export(source, recipe: recipe, to: out)
        let result = try await VideoSource(asset: AVURLAsset(url: out))
        #expect(abs(result.duration.seconds - 0.6 / speed) < 0.08, "\(result.duration.seconds)")
        let rate = speed < 1 ? 30.0 : 60
        // Even steps show that the frames in between are new and not repeated.
        let path = try await Stabilizer.analyze(result, engine: Samples.engine), steps = zip(path.places, path.places.dropFirst()).map { ($1.x - $0.x) * 640 }
        #expect(steps.allSatisfy { abs($0 - 240 * speed / rate) < 1.5 }, "\(steps.map { ($0 * 10).rounded() / 10 })")
        // Starts at the kept part, with the colors of the original.
        let x = Samples.pixels(try await Self.frame(source, 0.2)), y = Samples.pixels(try await Self.frame(result, 0)), mean = zip(x, y).map { Double(abs($0.y - $1.y)) }.reduce(0, +) / Double(x.count)
        #expect(mean < 0.02, "\(mean)")
    }

    @Test func isStored() throws {
        var recipe = Recipe(); recipe.motion = Motion(); recipe.motion!.speed = 0.25; recipe.motion!.stabilization = 40
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe && !recipe.isIdentity)
    }
}
