import AVFoundation
import CoreImage
import Foundation
#if !targetEnvironment(simulator)
import VideoToolbox
#endif

/// Clips with another speed. Slow parts get new frames in between when the camera did not record enough of them.
enum SlowMotion {
    /// New frames per recorded frame, so the slow clip still has at least 24 pictures per second.
    static func parts(rate: Double, speed: Double) -> Int { speed >= 1 || rate <= 0 ? 1 : max(Int((min(rate, 30) / (rate * speed) - 0.01).rounded(.up)), 1) }

    /// The kept part at the new speed, with sound. `folder` receives a temporary file if frames have to be computed.
    static func asset(_ source: VideoSource, range: CMTimeRange, speed: Double, folder: URL, engine: RenderEngine, progress: @escaping @Sendable (Double) -> Void) async throws -> AVAsset {
        guard let track = try await source.asset.loadTracks(withMediaType: .video).first else { throw VideoSource.Failure.noVideo }
        let (rate, transform) = try await track.load(.nominalFrameRate, .preferredTransform), parts = parts(rate: Double(rate), speed: speed)
        let result = AVMutableComposition(), length = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / speed)
        guard let video = result.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw VideoSource.Failure.noVideo }
        video.preferredTransform = transform
        var isDone = false
        if parts > 1 {
            let file = folder.appending(path: "slow.mov")
            // Without the model, or with an unusual size, every frame simply stays longer.
            if (try? await interpolate(track, of: source.asset, range: range, parts: parts, speed: speed, to: file, engine: engine, progress: progress)) != nil {
                let slow = AVURLAsset(url: file)
                if let part = try await slow.loadTracks(withMediaType: .video).first { try video.insertTimeRange(CMTimeRange(start: .zero, duration: try await slow.load(.duration)), of: part, at: .zero); isDone = true }
            }
            try Task.checkCancellation()
        }
        if !isDone {
            try video.insertTimeRange(range, of: track, at: .zero)
            video.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: length)
        }
        if let sound = try await source.asset.loadTracks(withMediaType: .audio).first, let audio = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            try audio.insertTimeRange(range, of: sound, at: .zero)
            audio.scaleTimeRange(CMTimeRange(start: .zero, duration: range.duration), toDuration: length)
        }
        return result
    }

    #if targetEnvironment(simulator)
    private static func interpolate(_ track: AVAssetTrack, of asset: AVAsset, range: CMTimeRange, parts: Int, speed: Double, to url: URL, engine: RenderEngine, progress: @Sendable (Double) -> Void) async throws { throw Upscaler.Failure.notAvailable }
    #else
    private static func interpolate(_ track: AVAssetTrack, of asset: AVAsset, range: CMTimeRange, parts: Int, speed: Double, to url: URL, engine: RenderEngine, progress: @Sendable (Double) -> Void) async throws {
        let natural = try await track.load(.naturalSize), width = Int(natural.width), height = Int(natural.height), transform = try await track.load(.preferredTransform)
        guard VTFrameRateConversionConfiguration.isSupported, let configuration = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height, usePrecomputedFlow: false, qualityPrioritization: .normal,
                                                                                                                   revision: VTFrameRateConversionConfiguration.defaultRevision) else { throw Upscaler.Failure.notAvailable }
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
        let frames = reader.outputProvider(for: output)

        let format = try await track.load(.formatDescriptions).first
        func tag(_ key: CFString) -> String? { format.flatMap { CMFormatDescriptionGetExtension($0, extensionKey: key) as? String } }
        let colors = [AVVideoColorPrimariesKey: tag(kCMFormatDescriptionExtension_ColorPrimaries) ?? AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: tag(kCMFormatDescriptionExtension_TransferFunction) ?? AVVideoTransferFunction_ITU_R_709_2,
                      AVVideoYCbCrMatrixKey: tag(kCMFormatDescriptionExtension_YCbCrMatrix) ?? AVVideoYCbCrMatrix_ITU_R_709_2]
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height, AVVideoColorPropertiesKey: colors,
                                                                          AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel, AVVideoQualityKey: 0.9]])
        input.transform = transform
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try reader.start()
        try writer.start()
        writer.startSession(atSourceTime: .zero)

        let processor = VTFrameProcessor()
        try processor.startSession(configuration: configuration)
        defer { processor.endSession() }
        /// The model works on plain color values, exactly as they are in the file.
        func plain(_ image: CIImage) throws -> (CVPixelBuffer, CGColorSpace) {
            let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)!
            let buffer = try Self.buffer(width, height, kCVPixelFormatType_64RGBAHalf)
            engine.context.render(image, to: buffer, bounds: image.extent, colorSpace: space)
            return (buffer, space)
        }
        func write(_ buffer: CVPixelBuffer, _ space: CGColorSpace, at time: Double) async throws {
            nonisolated(unsafe) let out = try Self.buffer(width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            for (key, value) in [(kCVImageBufferColorPrimariesKey, AVVideoColorPrimariesKey), (kCVImageBufferTransferFunctionKey, AVVideoTransferFunctionKey), (kCVImageBufferYCbCrMatrixKey, AVVideoYCbCrMatrixKey)] {
                CVBufferSetAttachment(out, key, colors[value]! as CFString, .shouldPropagate)
            }
            autoreleasepool { engine.context.render(CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space]), to: out, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: space) }
            try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: out), with: CMTime(seconds: time, preferredTimescale: 60000))
        }

        var last: (buffer: CVPixelBuffer, time: Double)?, start: Double?
        let between = try (1..<parts).map { _ in try Self.buffer(width, height, kCVPixelFormatType_64RGBAHalf) }
        while let sample = try await frames.next() {
            try Task.checkCancellation()
            guard case .pixelBuffer(let yuv) = sample.content else { continue }
            let time = sample.presentationTimeStamp, first = start ?? time.seconds, (buffer, space) = try autoreleasepool { try plain(yuv.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }) }
            start = first
            if let last {
                let begin = CMTime(seconds: last.time, preferredTimescale: 60000)
                let phases = (1..<parts).map { Float($0) / Float(parts) }
                guard let a = VTFrameProcessorFrame(buffer: last.buffer, presentationTimeStamp: begin), let b = VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: time) else { throw Upscaler.Failure.notAvailable }
                let targets = zip(between, phases).compactMap { VTFrameProcessorFrame(buffer: $0, presentationTimeStamp: CMTime(seconds: last.time + (time.seconds - last.time) * Double($1), preferredTimescale: 60000)) }
                guard targets.count == between.count, let parameters = VTFrameRateConversionParameters(sourceFrame: a, nextFrame: b, opticalFlow: nil, interpolationPhase: phases, submissionMode: .sequential, destinationFrames: targets)
                else { throw Upscaler.Failure.notAvailable }
                try await processor.process(parameters: parameters)
                for (target, phase) in zip(between, phases) { try await write(target, space, at: (last.time + (time.seconds - last.time) * Double(phase) - first) / speed) }
            }
            try await write(buffer, space, at: (time.seconds - first) / speed)
            last = (buffer, time.seconds)
            progress(min((time.seconds - range.start.seconds) / max(range.duration.seconds, 0.01), 1))
        }
        guard last != nil else { throw VideoSource.Failure.noVideo }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(seconds: range.duration.seconds / speed, preferredTimescale: 60000))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? VideoSource.Failure.noVideo }
    }

    private static func buffer(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, format, [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer)
        guard let buffer else { throw VideoSource.Failure.noVideo }
        return buffer
    }
    #endif
}
