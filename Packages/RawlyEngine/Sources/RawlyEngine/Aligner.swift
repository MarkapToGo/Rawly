import CoreImage
import Foundation
import simd
import Vision

/// Finds out how two photos of the same place lie on top of each other. Brightness does not matter, only drawing.
enum Aligner {
    /// Fine drawing of a photo without its brightness: every value compared with its surroundings.
    struct Gray {
        let width: Int, height: Int
        var values: [Float]
        /// 0 where the photo is empty.
        var weights: [Float]

        /// Half the size.
        var half: Gray {
            let w = max(width / 2, 1), h = max(height / 2, 1)
            var v = [Float](repeating: 0, count: w * h), m = v
            for y in 0..<h { for x in 0..<w {
                let i = y * 2 * width + x * 2, r = min(x * 2 + 1, width - 1) - x * 2, d = (min(y * 2 + 1, height - 1) - y * 2) * width
                v[y * w + x] = (values[i] + values[i + r] + values[i + d] + values[i + d + r]) / 4
                m[y * w + x] = min(min(weights[i], weights[i + r]), min(weights[i + d], weights[i + d + r]))
            } }
            return Gray(width: w, height: h, values: v, weights: m)
        }
    }

    /// Row 0 is the top of the photo.
    static func gray(_ image: CIImage, width: Int, engine: RenderEngine) -> Gray {
        let factor = CGFloat(width) / image.extent.width, height = max(Int((image.extent.height * factor).rounded()), 1)
        let moved = image.transformed(by: .init(translationX: -image.extent.minX, y: -image.extent.minY))
        let small = moved.transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        engine.context.render(small, toBitmap: &pixels, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        let light = pixels.map { log2(max($0.x * 0.23 + $0.y * 0.69 + $0.z * 0.08, 0.002)) }, weights = pixels.map { $0.w > 0.99 ? Float(1) : 0 }
        // Box blur with running sums.
        let r = max(width / 24, 2)
        func blur(_ v: [Float]) -> [Float] {
            var a = v, b = v
            for y in 0..<height { var sum: Float = 0, n: Float = 0; for x in -r..<width {
                if x + r < width { sum += v[y * width + x + r]; n += 1 }; if x - r - 1 >= 0 { sum -= v[y * width + x - r - 1]; n -= 1 }; if x >= 0 { a[y * width + x] = sum / n }
            } }
            for x in 0..<width { var sum: Float = 0, n: Float = 0; for y in -r..<height {
                if y + r < height { sum += a[(y + r) * width + x]; n += 1 }; if y - r - 1 >= 0 { sum -= a[(y - r - 1) * width + x]; n -= 1 }; if y >= 0 { b[y * width + x] = sum / n }
            } }
            return b
        }
        // Empty corners must not count, otherwise their border matches itself.
        let sums = blur(zip(light, weights).map { $0 * $1 }), shares = blur(weights)
        let values = light.indices.map { weights[$0] > 0 ? min(max(light[$0] - sums[$0] / max(shares[$0], 1e-3), -2), 2) : 0 }
        return Gray(width: width, height: height, values: values, weights: weights)
    }

    /// How alike two pictures are where `b`, moved by `x`, `y`, covers `a`. 1 is the same, 0 is unrelated.
    static func likeness(_ a: Gray, _ b: Gray, _ x: Int, _ y: Int, minimum: Double = 0.12, step: Int = 1) -> Double {
        let left = max(x, 0), right = min(a.width, b.width + x), top = max(y, 0), bottom = min(a.height, b.height + y)
        guard right - left > 3, bottom - top > 3, Double((right - left) * (bottom - top)) >= Double(a.width * a.height) * minimum else { return -1 }
        var sa: Float = 0, sb: Float = 0, saa: Float = 0, sbb: Float = 0, sab: Float = 0, n: Float = 0
        a.values.withUnsafeBufferPointer { av in b.values.withUnsafeBufferPointer { bv in a.weights.withUnsafeBufferPointer { aw in b.weights.withUnsafeBufferPointer { bw in
            for row in stride(from: top, to: bottom, by: step) {
                var i = row * a.width + left, j = (row - y) * b.width + left - x
                for _ in stride(from: left, to: right, by: step) {
                    let w = aw[i] * bw[j], p = av[i], q = bv[j]
                    sa += w * p; sb += w * q; saa += w * p * p; sbb += w * q * q; sab += w * p * q; n += w
                    i += step; j += step
                }
            }
        } } } }
        guard n > 16 else { return -1 }
        let va = saa - sa * sa / n, vb = sbb - sb * sb / n
        guard va > 1e-4, vb > 1e-4 else { return 0 }
        return Double((sab - sa * sb / n) / (va * vb).squareRoot())
    }

    /// Best move of `b`, in parts of the width, y goes down. `reach` limits it, also in parts of width and height.
    static func move(_ a: Gray, _ b: Gray, reach: (x: Double, y: Double)) -> (x: Double, y: Double, likeness: Double) {
        var levels = [(a, b)]
        while levels.last!.0.width > 100 { levels.append((levels.last!.0.half, levels.last!.1.half)) }
        let (ca, cb) = levels.last!, rx = Int(reach.x * Double(ca.width)), ry = Int(reach.y * Double(ca.height))
        // Several candidates, because the coarsest pictures can be misleading.
        var found: [(x: Int, y: Int, value: Double)] = []
        for y in -ry...ry { for x in -rx...rx { found.append((x, y, likeness(ca, cb, x, y))) } }
        found.sort { $0.value > $1.value }
        var best: [(x: Int, y: Int, value: Double)] = []
        for f in found where best.count < 5 && !best.contains(where: { abs($0.x - f.x) < 3 && abs($0.y - f.y) < 3 }) { best.append(f) }
        for (la, lb) in levels.dropLast().reversed() {
            best = best.map { old in
                var top = (x: old.x * 2, y: old.y * 2, value: -1.0)
                for y in (old.y * 2 - 2)...(old.y * 2 + 2) { for x in (old.x * 2 - 2)...(old.x * 2 + 2) {
                    let v = likeness(la, lb, x, y, step: la.width > 300 ? 2 : 1)
                    if v > top.value { top = (x, y, v) }
                } }
                return top
            }
        }
        let top = best.max { $0.value < $1.value }!
        // Between the pixels: the top of a parabola.
        func fine(_ l: Double, _ m: Double, _ r: Double) -> Double { let d = l - 2 * m + r; return d < -1e-9 ? min(max((l - r) / (2 * d), -0.5), 0.5) : 0 }
        let m = likeness(a, b, top.x, top.y)
        let dx = fine(likeness(a, b, top.x - 1, top.y), m, likeness(a, b, top.x + 1, top.y)), dy = fine(likeness(a, b, top.x, top.y - 1), m, likeness(a, b, top.x, top.y + 1))
        return ((Double(top.x) + dx) / Double(a.width), (Double(top.y) + dy) / Double(a.width), m)
    }

    // MARK: Transforms of pixels, y goes up

    static func shift(_ x: Double, _ y: Double) -> simd_double3x3 { simd_double3x3(rows: [SIMD3(1, 0, x), SIMD3(0, 1, y), SIMD3(0, 0, 1)]) }

    static func point(_ m: simd_double3x3, _ x: Double, _ y: Double) -> CGPoint { let p = m * SIMD3(x, y, 1); return CGPoint(x: p.x / p.z, y: p.y / p.z) }

    static func transform(_ image: CIImage, _ m: simd_double3x3) -> CIImage {
        let e = image.extent
        func corner(_ x: CGFloat, _ y: CGFloat) -> CIVector { CIVector(cgPoint: point(m, x, y)) }
        return image.applyingFilter("CIPerspectiveTransform", parameters: ["inputBottomLeft": corner(e.minX, e.minY), "inputBottomRight": corner(e.maxX, e.minY), "inputTopLeft": corner(e.minX, e.maxY), "inputTopRight": corner(e.maxX, e.maxY)])
    }

    /// Small turns and tilts that a move alone cannot describe. Both pictures have the same extent and nearly match. `nil` when that brings nothing.
    static func refine(_ a: CIImage, _ b: CIImage, engine: RenderEngine) -> simd_double3x3? {
        let e = a.extent, factor = min(1400 / max(e.width, e.height), 1)
        func small(_ image: CIImage) -> CGImage? {
            let s = image.transformed(by: .init(translationX: -e.minX, y: -e.minY)).transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
            // Without brightness and color, like the move.
            let gray = Kernels.color("drawing", s.extent, [s, s.clampedToExtent().applyingGaussianBlur(sigma: 24).cropped(to: s.extent)])
            return engine.context.createCGImage(gray, from: CGRect(x: 0, y: 0, width: (e.width * factor).rounded(.down), height: (e.height * factor).rounded(.down)), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        guard let ca = small(a), let cb = small(b) else { return nil }
        let request = VNHomographicImageRegistrationRequest(targetedCGImage: cb)
        guard (try? VNImageRequestHandler(cgImage: ca).perform([request])) != nil, let w = request.results?.first?.warpTransform else { return nil }
        let warp = simd_double3x3(SIMD3(Double(w[0].x), Double(w[0].y), Double(w[0].z)), SIMD3(Double(w[1].x), Double(w[1].y), Double(w[1].z)), SIMD3(Double(w[2].x), Double(w[2].y), Double(w[2].z)))
        let scale = simd_double3x3(diagonal: SIMD3(factor, factor, 1)), result = shift(e.minX, e.minY) * scale.inverse * warp * scale * shift(-e.minX, -e.minY)
        // A real correction is small. Anything else is a wrong match.
        let limit = max(e.width, e.height) * 0.05
        for (x, y) in [(e.minX, e.minY), (e.maxX, e.minY), (e.minX, e.maxY), (e.maxX, e.maxY)] {
            let p = point(result, x, y)
            guard hypot(p.x - x, p.y - y) < limit else { return nil }
        }
        let width = 480, reference = gray(a, width: width, engine: engine)
        let old = likeness(reference, gray(b, width: width, engine: engine), 0, 0)
        let new = likeness(reference, gray(transform(b, result).composited(over: CIImage(color: .clear).cropped(to: e)).cropped(to: e), width: width, engine: engine), 0, 0)
        return new > old + 0.002 ? result : nil
    }
}
