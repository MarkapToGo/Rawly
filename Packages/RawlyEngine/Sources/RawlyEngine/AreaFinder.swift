import CoreImage
import ImageIO
import Vision

/// Finds subjects, people, the sky and tapped objects with the models of the system. Nothing leaves the device.
public enum AreaFinder {
    public enum Failure: Error { case nothingFound, notAvailable }

    /// `point` is a part of the photo before the crop, origin at the bottom left. Only objects need it.
    public static func find(_ kind: MaskShape.Area, at point: CGPoint? = nil, in base: BaseImage, engine: RenderEngine) async throws -> MaskShape {
        let photo = try photo(base, engine: engine)
        let mask: CIImage
        switch kind {
        case .subject, .person:
            let handler = ImageRequestHandler(photo)
            let found = kind == .subject ? try await handler.perform(GenerateForegroundInstanceMaskRequest()) : try await handler.perform(GeneratePersonInstanceMaskRequest())
            guard let found, !found.allInstances.isEmpty else { throw Failure.nothingFound }
            mask = CIImage(cvPixelBuffer: try found.generateScaledMask(for: found.allInstances, scaledToImageFrom: handler), options: [.colorSpace: NSNull()])
        case .object:
            guard let point else { throw Failure.nothingFound }
            let matte = try await segment(.init(seedPoint: NormalizedPoint(x: point.x, y: point.y)), photo, engine: engine)
            guard let data = matte.data else { throw Failure.nothingFound }
            return .area(kind: kind, point: point, image: data)
        case .sky:
            guard let data = try await SkyFinder.find(in: photo, engine: engine).data else { throw Failure.nothingFound }
            return .area(kind: kind, point: nil, image: data)
        }
        guard let data = try useful(matte(mask, width: photo.width, height: photo.height, engine: engine)).data else { throw Failure.nothingFound }
        return .area(kind: kind, point: point, image: data)
    }

    /// The photo as the models see it.
    static func photo(_ base: BaseImage, engine: RenderEngine) throws -> CGImage {
        // SDR and at most 1536 pixels: more does not help the models.
        let sdr = Pipeline.render(base, Recipe()), factor = min(1536 / max(sdr.extent.width, sdr.extent.height), 1)
        let small = sdr.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
        let size = CGSize(width: max((sdr.extent.width * factor).rounded(), 1), height: max((sdr.extent.height * factor).rounded(), 1))
        guard let photo = engine.context.createCGImage(small, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { throw Failure.notAvailable }
        return photo
    }

    /// One object, for a point or a box.
    static func segment(_ request: GenerateIterativeSegmentationRequest, _ photo: CGImage, engine: RenderEngine) async throws -> Matte {
        // The system keeps this model outside the app and fetches it from Apple once.
        if await request.assetStatus != .ready {
            // Not `Progress`: Foundation locks up and stops the app when its bridge is freed during the download.
            let progress = ProgressManager(totalCount: 1)
            defer { withExtendedLifetime(progress) {} }
            try await request.downloadAssets(progress: progress.subprogress(assigningCount: 1))
        }
        guard let found = try await request.perform(on: photo) else { throw Failure.nothingFound }
        return try useful(matte(CIImage(cgImage: try found.cgImage, options: [.colorSpace: NSNull()]), width: photo.width, height: photo.height, engine: engine))
    }

    /// The outermost pixels of what the system finds are half transparent and would leave a rim.
    static func matte(_ mask: CIImage, width: Int, height: Int, engine: RenderEngine, rim: CGFloat = 3) -> Matte {
        let size = CGSize(width: width, height: height), inner = mask.cropped(to: mask.extent.insetBy(dx: rim, dy: rim)).clampedToExtent()
        let scaled = inner.transformed(by: .init(translationX: -mask.extent.minX, y: -mask.extent.minY)).transformed(by: .init(scaleX: size.width / mask.extent.width, y: size.height / mask.extent.height))
        var pixels = [UInt8](repeating: 0, count: width * height)
        engine.context.render(scaled, toBitmap: &pixels, rowBytes: width, bounds: CGRect(origin: .zero, size: size), format: .R8, colorSpace: nil)
        return Matte(width: width, height: height, pixels: pixels)
    }

    /// An empty or a full mask selects nothing useful.
    private static func useful(_ matte: Matte) throws -> Matte {
        let share = Double(matte.pixels.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }) / Double(matte.pixels.count)
        guard share > 0.0005, share < 0.999 else { throw Failure.nothingFound }
        return matte
    }

    /// Where a found area lies, 0...1 with the origin at the bottom left like all masks.
    static func bounds(of shape: MaskShape) -> CGRect? {
        guard case .area(_, _, let data) = shape, let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        context.flush()
        let hits = pixels.indices.filter { pixels[$0] > 100 }
        guard let first = hits.first, let last = hits.last else { return nil }
        let left = hits.map { $0 % side }.min()!, right = hits.map { $0 % side }.max()!
        // The first row of the bitmap is the top.
        return CGRect(x: Double(left) / Double(side), y: 1 - Double(last / side + 1) / Double(side), width: Double(right - left + 1) / Double(side), height: Double(last / side - first / side + 1) / Double(side))
    }

    /// Finds the areas again, for masks that come from another photo. What cannot be found is removed.
    public static func refresh(_ masks: [Mask], in base: BaseImage, engine: RenderEngine) async -> [Mask] {
        var result: [Mask] = []
        for var mask in masks {
            var parts: [MaskPart] = []
            for var part in mask.parts {
                if case .area(let kind, _, _) = part.shape {
                    // A tapped object is at another place in another photo.
                    guard kind != .object, let shape = try? await find(kind, in: base, engine: engine) else { continue }
                    part.shape = shape
                }
                parts.append(part)
            }
            // Without its first part the rest would select something else.
            guard let first = mask.parts.first, parts.first?.id == first.id else { continue }
            mask.parts = parts
            result.append(mask)
        }
        return result
    }
}
