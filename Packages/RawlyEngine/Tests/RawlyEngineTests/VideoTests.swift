import AVFoundation
import CoreImage
import Testing
@testable import RawlyEngine

@Suite struct VideoTests {
    /// A short file: a gray ramp above a field in the color of skin.
    static func movie(in folder: URL, hdr: Bool, turned: Bool = false) async throws -> URL {
        let url = folder.appending(path: "in.mov"), writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let color: [String: Any] = hdr ? [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
            : [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: 320, AVVideoHeightKey: 192, AVVideoColorPropertiesKey: color]
        if hdr { settings[AVVideoCompressionPropertiesKey] = [AVVideoProfileLevelKey: "HEVC_Main10_AutoLevel"] }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        if turned { input.transform = CGAffineTransform(rotationAngle: .pi / 2) }
        let format = hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        let space = CGColorSpace(name: hdr ? CGColorSpace.itur_2100_HLG : CGColorSpace.itur_709)!
        let base = Samples.base(width: 320, height: 192) { u, v in v < 0.5 ? SIMD3(repeating: u * (hdr ? 3 : 1)) : SIMD3(0.45, 0.25, 0.12) }
        for i in 0..<12 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 320, 192, format, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            nonisolated(unsafe) let frame = try #require(buffer)
            Samples.engine.context.render(base.image, to: frame, bounds: base.image.extent, colorSpace: space)
            for (key, value) in [(kCVImageBufferColorPrimariesKey, hdr ? kCVImageBufferColorPrimaries_ITU_R_2020 : kCVImageBufferColorPrimaries_ITU_R_709_2),
                                 (kCVImageBufferTransferFunctionKey, hdr ? kCVImageBufferTransferFunction_ITU_R_2100_HLG : kCVImageBufferTransferFunction_ITU_R_709_2),
                                 (kCVImageBufferYCbCrMatrixKey, hdr ? kCVImageBufferYCbCrMatrix_ITU_R_2020 : kCVImageBufferYCbCrMatrix_ITU_R_709_2)] { CVBufferSetAttachment(frame, key, value, .shouldPropagate) }
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: frame), with: CMTime(value: CMTimeValue(i), timescale: 24))
        }
        receiver.finish()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }

    /// First frame in the working space.
    static func pixels(_ url: URL) async throws -> (values: [SIMD4<Float>], width: Int, height: Int) {
        let source = try await VideoSource(asset: AVURLAsset(url: url)), generator = AVAssetImageGenerator(asset: source.asset)
        generator.appliesPreferredTrackTransform = true
        generator.dynamicRangePolicy = .matchSource
        generator.requestedTimeToleranceAfter = .zero
        let image = CIImage(cgImage: try await generator.image(at: CMTime(value: 4, timescale: 24)).image)
        return (Samples.pixels(image), Int(image.extent.width), Int(image.extent.height))
    }

    @Test(arguments: [false, true]) func exportWithoutEditsKeepsTheColors(hdr: Bool) async throws {
        let folder = try Samples.temporaryFolder(), url = try await Self.movie(in: folder, hdr: hdr), out = folder.appending(path: "out.mov")
        let source = try await VideoSource(asset: AVURLAsset(url: url))
        #expect(source.isHDR == hdr && source.size == CGSize(width: 320, height: 192))
        try await VideoRenderer.export(source, recipe: Recipe(), to: out)
        let result = try await VideoSource(asset: AVURLAsset(url: out))
        #expect(result.isHDR == hdr && result.size == source.size && abs(result.duration.seconds - source.duration.seconds) < 0.05)
        let a = try await Self.pixels(url), b = try await Self.pixels(out)
        for (x, y) in [(40, 40), (160, 40), (280, 40), (160, 150)] {
            let p = a.values[y * a.width + x], q = b.values[y * b.width + x]
            for c in 0..<3 { #expect(abs(p[c] - q[c]) < 0.03 + 0.05 * p[c], "\(hdr) \(x) \(y) \(p) \(q)") }
        }
    }

    /// The same preset gives the same color on a photo and in a video.
    @Test func presetMatchesThePhoto() async throws {
        let folder = try Samples.temporaryFolder(), url = try await Self.movie(in: folder, hdr: false), out = folder.appending(path: "out.mov")
        let source = try await VideoSource(asset: AVURLAsset(url: url))
        var recipe = Samples.preset("cinematic.blockbuster").apply(to: Recipe())
        // These depend on the place, so a small shift would hide the real question.
        for key in [Adjustment.grain, .vignette, .halation, .clarity] { recipe[key] = 0 }
        try await VideoRenderer.export(source, recipe: recipe, to: out)
        let before = try await Self.pixels(url), after = try await Self.pixels(out)
        let photo = Samples.base(width: 320, height: 192) { u, v in
            let p = before.values[Int(v * 191.999) * 320 + Int(u * 319.999)]
            return SIMD3(Double(p.x), Double(p.y), Double(p.z))
        }
        let wanted = Samples.pixels(Pipeline.render(photo, recipe))
        for (x, y) in [(60, 40), (160, 40), (280, 40), (160, 150)] {
            for c in 0..<3 { #expect(abs(wanted[y * 320 + x][c] - after.values[y * 320 + x][c]) < 0.035, "\(x) \(y) \(wanted[y * 320 + x]) \(after.values[y * 320 + x])") }
        }
    }

    @Test func turnedVideosStayUpright() async throws {
        let folder = try Samples.temporaryFolder(), url = try await Self.movie(in: folder, hdr: false, turned: true), out = folder.appending(path: "out.mov")
        let source = try await VideoSource(asset: AVURLAsset(url: url))
        #expect(source.size == CGSize(width: 192, height: 320))
        try await VideoRenderer.export(source, recipe: Recipe(), to: out)
        #expect(try await VideoSource(asset: AVURLAsset(url: out)).size == source.size)
        let a = try await Self.pixels(url), b = try await Self.pixels(out)
        #expect(a.width == b.width && abs(a.values[60 * a.width + 40].x - b.values[60 * b.width + 40].x) < 0.04)
        #expect(try await VideoRenderer.frame(source, at: .zero, longEdge: 160).image.extent.height > 100)
    }

    @Test func grainMoves() {
        let base = Samples.base(width: 60, height: 40) { _, _ in SIMD3(repeating: 0.2) }
        var recipe = Recipe(), options = Pipeline.Options()
        recipe[.grain] = 60
        let first = Samples.pixels(Pipeline.render(base, recipe, options))
        options.frame = 1
        #expect(Samples.pixels(Pipeline.render(base, recipe, options)) != first)
    }

    /// The crop shows the right part, also with the smaller frames of the preview.
    @Test(arguments: [nil, 100] as [CGFloat?]) func cropAndTrim(longEdge: CGFloat?) async throws {
        let folder = try Samples.temporaryFolder(), url = try await Self.movie(in: folder, hdr: false), out = folder.appending(path: "out.mov")
        let source = try await VideoSource(asset: AVURLAsset(url: url))
        var recipe = Recipe()
        // The lower half without the ramp, with an odd width.
        recipe.geometry.crop = CGRect(x: 0.25, y: 0.55, width: 0.503, height: 0.4)
        recipe.clip = ClipRange(start: 0.125, end: 0.375)
        #expect(VideoRenderer.outputSize(source, recipe: recipe) == CGSize(width: 160, height: 76))
        try await VideoRenderer.export(source, recipe: recipe, to: out, longEdge: longEdge)
        let result = try await VideoSource(asset: AVURLAsset(url: out))
        #expect(result.size == CGSize(width: 160, height: 76))
        #expect(abs(result.duration.seconds - 0.25) < 0.05)
        let generator = AVAssetImageGenerator(asset: result.asset)
        let image = CIImage(cgImage: try await generator.image(at: .zero).image), pixels = Samples.pixels(image)
        let before = try await Self.pixels(url).values[150 * 320 + 160]
        for index in [161 * 5, 160 * 38 + 80, 160 * 70 + 150] { #expect(abs(pixels[index].x - before.x) < 0.03 && abs(pixels[index].z - before.z) < 0.03, "\(pixels[index]) \(before)") }
    }

    @Test func trimStaysInside() async throws {
        let source = try await VideoSource(asset: AVURLAsset(url: Self.movie(in: Samples.temporaryFolder(), hdr: false)))
        var recipe = Recipe()
        for clip in [ClipRange(start: -3, end: 99), ClipRange(start: 5, end: 2), ClipRange(start: .nan, end: 1)] {
            recipe.clip = clip
            let range = VideoRenderer.timeRange(source, recipe: recipe)
            #expect(range.start >= .zero && range.end <= source.duration + CMTime(value: 1, timescale: 600) && range.duration.seconds > 0.05)
        }
        #expect(try RecipeCoder.decode(RecipeCoder.encode({ var r = Recipe(); r.clip = ClipRange(start: 1, end: 2.5); return r }())).clip == ClipRange(start: 1, end: 2.5))
    }
}
