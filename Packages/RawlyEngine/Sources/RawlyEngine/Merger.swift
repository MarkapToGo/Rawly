import CoreImage
import Foundation
import simd

/// Makes one photo out of several: different exposures of one scene, or a panorama.
public enum Merger {
    public enum Failure: Error { case tooFew, doNotMatch }
    public enum Kind: String, Sendable { case exposures, panorama }

    /// Photos in memory at the same time. More brings hardly anything.
    public static let most = 9

    /// Writes a new HEIC file. The originals are only read.
    public static func merge(_ sources: [PhotoSource], _ kind: Kind, engine: RenderEngine, to url: URL, progress: @Sendable (Double) -> Void = { _ in }) throws {
        guard sources.count > 1 else { throw Failure.tooFew }
        defer { engine.clearCaches() }
        let sources = Array(sources.prefix(most))
        var bases: [BaseImage] = []
        for (i, source) in sources.enumerated() {
            try Task.checkCancellation()
            // Several photos need memory: 12 megapixels of each are enough.
            try autoreleasepool { bases.append(try engine.decode(source, options: RawOptions(), longEdge: kind == .panorama ? 3000 : 4100)) }
            progress(Double(i + 1) / Double(sources.count) * 0.4)
        }
        var settings = ExportSettings()
        settings.quality = 0.95; settings.hdr = kind == .exposures; settings.includesLocation = true
        var recipe = Recipe(), result: BaseImage
        switch kind {
        case .exposures:
            result = try exposures(bases, engine: engine) { progress(0.4 + $0 * 0.4) }
            // Shows what was won in the brightest and darkest places. More is up to the sliders.
            if result.headroom > 1.05 { recipe[.highlights] = -45; recipe[.shadows] = 30 }
        case .panorama:
            let lens = sources[0].properties["{Exif}"] as? [String: Any]
            result = try panorama(bases, focalLength: lens?["FocalLenIn35mmFilm"] as? Double, engine: engine) { progress(0.4 + $0 * 0.4) }
        }
        bases = []
        engine.clearCaches()
        var properties = sources[0].properties
        // The size and direction of the first photo are no longer true.
        for key in ["Orientation", "PixelWidth", "PixelHeight"] { properties[key] = nil }
        try engine.export(result, properties: properties, recipe: recipe, settings: settings, to: url)
        progress(1)
    }

    // MARK: Exposures

    /// All exposures in the light of the middle one. Every pixel comes mostly from the photos with the most light that are not burnt out.
    static func exposures(_ bases: [BaseImage], engine: RenderEngine, progress: (Double) -> Void = { _ in }) throws -> BaseImage {
        let brightness = bases.map { median($0.image, engine) }
        let order = bases.indices.sorted { brightness[$0] < brightness[$1] }, middle = order[order.count / 2], reference = bases[middle], extent = reference.image.extent
        let drawing = Aligner.gray(reference.image, width: 640, engine: engine)
        var sum: CIImage?, headroom = reference.headroom
        for (step, i) in ([middle] + bases.indices.filter { $0 != middle }).enumerated() {
            try Task.checkCancellation()
            var image = bases[i].image, gain = 1.0
            if i != middle {
                guard abs(image.extent.width / image.extent.height - extent.width / extent.height) < 0.02 else { throw Failure.doNotMatch }
                image = image.transformed(by: .init(scaleX: extent.width / image.extent.width, y: extent.height / image.extent.height))
                let move = Aligner.move(drawing, Aligner.gray(image, width: 640, engine: engine), reach: (0.12, 0.12))
                guard move.likeness > 0.25 else { throw Failure.doNotMatch }
                var place = Aligner.shift(move.x * extent.width, -move.y * extent.width)
                let moved = Aligner.transform(image, place).composited(over: CIImage(color: .clear).cropped(to: extent)).cropped(to: extent)
                if let better = Aligner.refine(reference.image, moved, engine: engine) { place = better * place }
                image = Aligner.transform(image, place).composited(over: CIImage(color: .clear).cropped(to: extent)).cropped(to: extent)
                gain = ratio(reference.image, image, engine)
            }
            headroom = max(headroom, bases[i].headroom * gain)
            // Color and weight in one picture: rgb times weight, and the weight.
            let soft = image.clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: extent), softReference = reference.image.clampedToExtent().applyingGaussianBlur(sigma: 2).cropped(to: extent)
            let part = Kernels.color("exposure", extent, [image, soft, softReference, CIVector(x: gain, y: bases[i].headroom, z: i == middle ? 1 : 0, w: reference.headroom)])
            let next = sum.map { Kernels.color("addAll", extent, [$0, part]) } ?? part
            guard let stored = engine.stored(next, isData: true) else { throw PhotoError.renderFailed }
            sum = stored
            engine.clearCaches()
            progress(Double(step + 1) / Double(bases.count))
        }
        guard let image = engine.stored(Kernels.color("divided", extent, [sum!])) else { throw PhotoError.renderFailed }
        let peak = image.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]), p = engine.pixel(peak, at: .zero)
        return BaseImage(image: image, scale: 1, fullSize: extent.size, headroom: min(max(min(headroom, CGFloat(max(p.x, p.y, p.z))), 1), 8))
    }

    private static func values(_ image: CIImage, _ engine: RenderEngine) -> [SIMD4<Float>] {
        let w = 160, h = max(Int(160 * image.extent.height / image.extent.width), 1)
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        let small = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY)).transformed(by: .init(scaleX: 160 / image.extent.width, y: 160 / image.extent.width), highQualityDownsample: true)
        engine.context.render(small, toBitmap: &pixels, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        return pixels
    }

    private static func light(_ p: SIMD4<Float>) -> Float { p.x * 0.229 + p.y * 0.692 + p.z * 0.079 }

    private static func median(_ image: CIImage, _ engine: RenderEngine) -> Float { let v = values(image, engine).map(light).sorted(); return v[v.count / 2] }

    /// How much brighter `a` is than `b`, from the places where both show drawing.
    static func ratio(_ a: CIImage, _ b: CIImage, _ engine: RenderEngine) -> Double {
        let pairs = zip(values(a, engine), values(b, engine)).filter { $1.w > 0.99 && $0.w > 0.99 }
        for range in [Float(0.03)...0.75, 0.004...0.95] {
            let ratios = pairs.filter { range.contains(light($0)) && range.contains(light($1)) }.map { light($0) / light($1) }.sorted()
            if ratios.count > 60 { return Double(ratios[ratios.count / 2]) }
        }
        return 1
    }

    // MARK: Panorama

    /// The photos in the order they were taken. Vertical ones are turned, joined and turned back.
    static func panorama(_ bases: [BaseImage], focalLength: Double?, engine: RenderEngine, progress: (Double) -> Void = { _ in }) throws -> BaseImage {
        let images = bases.map(\.image)
        guard let upright = try join(images, focalLength, engine, progress) ?? join(images.map(turned), focalLength, engine, progress).map({ turnedBack($0) }) else { throw Failure.doNotMatch }
        let e = upright.extent, moved = upright.transformed(by: .init(translationX: -e.minX, y: -e.minY))
        return BaseImage(image: moved, scale: 1, fullSize: e.size, headroom: 1)
    }

    private static func turned(_ image: CIImage) -> CIImage { let t = image.oriented(.right); return t.transformed(by: .init(translationX: -t.extent.minX, y: -t.extent.minY)) }
    private static func turnedBack(_ image: CIImage) -> CIImage { image.oriented(.left) }

    /// Photos side by side. `nil` when they do not belong together this way.
    private static func join(_ images: [CIImage], _ focalLength: Double?, _ engine: RenderEngine, _ progress: (Double) -> Void) throws -> CIImage? {
        // On a cylinder around the camera, turning the camera only moves the photo sideways.
        let first = images[0].extent.size, long = max(first.width, first.height), focal = (focalLength ?? 26) / 36 * long
        guard images.allSatisfy({ abs($0.extent.width - images[0].extent.width) < 2 && abs($0.extent.height - images[0].extent.height) < 2 }) else { throw Failure.doNotMatch }
        let width = (2 * atan(first.width / 2 / focal) * focal).rounded(.down), area = CGRect(x: 0, y: 0, width: width, height: first.height)
        let round = images.map { Kernels.general("cylinder", area, reach: first.width * 0.2, [$0, CIVector(x: first.width / 2, y: first.height / 2, z: width / 2, w: focal), CIVector(x: first.width, y: first.height)]) }

        var places = [Aligner.shift(0, 0)], gains = [1.0]
        let drawings = round.map { Aligner.gray($0, width: 512, engine: engine) }
        for i in 1..<round.count {
            try Task.checkCancellation()
            let move = Aligner.move(drawings[i - 1], drawings[i], reach: (0.88, 0.2))
            guard move.likeness > 0.35, abs(move.x) > 0.03 else { return nil }
            var step = Aligner.shift((move.x * width).rounded(), (-move.y * width).rounded())
            let overlap = area.intersection(area.offsetBy(dx: (move.x * width).rounded(), dy: (-move.y * width).rounded()))
            if overlap.width > 200, overlap.height > 200, let better = Aligner.refine(round[i - 1].cropped(to: overlap), Aligner.transform(round[i], step).cropped(to: overlap), engine: engine) { step = better * step }
            places.append(places[i - 1] * step)
            // The camera sets every photo a little brighter or darker.
            let there = Aligner.transform(round[i], step).cropped(to: overlap), gain = ratio(round[i - 1].cropped(to: overlap), there, engine)
            gains.append(gains[i - 1] * min(max(gain, 0.5), 2))
            progress(Double(i) / Double(round.count))
        }
        // The whole panorama gets the light of its middle.
        let even = pow(gains.reduce(1, *), 1 / Double(gains.count))
        var sharp: CIImage?, soft: CIImage?, bounds = CGRect.null
        for (image, place) in zip(round, places) { bounds = bounds.union(Aligner.transform(image, place).extent) }
        bounds = bounds.integral
        // Large results are made smaller, so an iPhone can write them.
        let factor = min((48_000_000 / (bounds.width * bounds.height)).squareRoot(), 1), full = CGRect(x: 0, y: 0, width: (bounds.width * factor).rounded(.down), height: (bounds.height * factor).rounded(.down))
        let fit = simd_double3x3(diagonal: SIMD3(factor, factor, 1)) * Aligner.shift(-bounds.minX, -bounds.minY)
        let empty = CIImage(color: .clear).cropped(to: full), sigma = first.height * factor * 0.02
        for i in round.indices {
            try Task.checkCancellation()
            // Weight: how far from the border. Fine drawing changes over quickly, so nothing appears twice. Wide areas change over slowly, so no step shows in the sky.
            let weighted = Kernels.color("edgeWeight", area, [round[i], CIVector(x: width, y: first.height), gains[i] / even])
            let placed = Aligner.transform(weighted, fit * places[i]).composited(over: empty).cropped(to: full)
            let blurred = placed.applyingGaussianBlur(sigma: sigma).cropped(to: full)
            let fine = Kernels.color("panoramaPart", full, [placed, blurred, 1.0]), wide = Kernels.color("panoramaPart", full, [placed, blurred, 0.0])
            sharp = engine.stored(sharp.map { Kernels.color("nearest", full, [$0, fine]) } ?? fine, isData: true)
            soft = engine.stored(soft.map { Kernels.color("addAll", full, [$0, wide]) } ?? wide, isData: true)
            engine.clearCaches()
        }
        guard let sharp, let soft, let joined = engine.stored(Kernels.color("panoramaSum", full, [soft, sharp])) else { throw PhotoError.renderFailed }
        return joined.cropped(to: inside(joined, engine))
    }

    /// The largest rectangle without empty places.
    static func inside(_ image: CIImage, _ engine: RenderEngine) -> CGRect {
        let e = image.extent, w = 400, h = max(Int(400 * e.height / e.width), 1)
        var pixels = [SIMD4<Float>](repeating: .zero, count: w * h)
        engine.context.render(image.transformed(by: .init(translationX: -e.minX, y: -e.minY)).transformed(by: .init(scaleX: CGFloat(w) / e.width, y: CGFloat(h) / e.height)), toBitmap: &pixels, rowBytes: w * 16,
                              bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        var heights = [Int](repeating: 0, count: w + 1), best = (area: 0, x: 0, y: 0, w: w, h: h)
        for y in 0..<h {
            for x in 0..<w { heights[x] = pixels[y * w + x].w > 0.99 ? heights[x] + 1 : 0 }
            var stack: [Int] = []
            for x in 0...w {
                while let top = stack.last, heights[top] >= heights[x] {
                    stack.removeLast()
                    let left = (stack.last ?? -1) + 1, size = heights[top] * (x - left)
                    if size > best.area { best = (size, left, y - heights[top] + 1, x - left, heights[top]) }
                }
                stack.append(x)
            }
        }
        // One small pixel of distance on every side.
        let sx = e.width / CGFloat(w), sy = e.height / CGFloat(h)
        return CGRect(x: e.minX + CGFloat(best.x) * sx, y: e.minY + CGFloat(h - best.y - best.h) * sy, width: CGFloat(best.w) * sx, height: CGFloat(best.h) * sy).insetBy(dx: sx, dy: sy).integral.intersection(e)
    }
}
