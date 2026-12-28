import CoreImage
import Foundation

/// Buildings photographed from below lean backwards: their walls meet somewhere above the photo.
/// Finds that point from the direction of all nearly upright edges and says how to make the walls parallel and upright.
public enum UprightDetector {
    public struct Correction: Sendable, Equatable {
        /// For `Geometry.perspectiveVertical`.
        public let vertical: Double
        /// For `Geometry.straighten`, in degrees.
        public let straighten: Double
    }

    /// One edge: its place, with the long edge of the photo from -1 to 1, and how far it leans to the right per step up.
    struct Edge { let x: Double, y: Double, lean: Double, weight: Double }

    public static func find(_ base: BaseImage, geometry: Geometry, engine: RenderEngine) -> Correction? {
        var turned = Recipe()
        turned.geometry.quarterTurns = geometry.quarterTurns
        turned.geometry.isFlipped = geometry.isFlipped
        let image = Pipeline.render(base, turned), scale = min(640 / max(image.extent.width, image.extent.height), 1)
        let width = Int(image.extent.width * scale), height = Int(image.extent.height * scale)
        guard width > 40, height > 40 else { return nil }
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        // A little softer than the pixels, so the direction of an edge is measured and not its steps.
        let small = image.clampedToExtent().transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true).applyingGaussianBlur(sigma: 1)
        engine.context.render(small, toBitmap: &pixels, rowBytes: width * 16, bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        let light = pixels.map { max(Double($0.x) * 0.25 + Double($0.y) * 0.65 + Double($0.z) * 0.1, 0).squareRoot() }
        let unit = Double(max(width, height)) / 2
        var across = [Double](repeating: 0, count: light.count), up = across
        for row in 1..<height - 1 {
            for column in 1..<width - 1 {
                func v(_ dx: Int, _ dy: Int) -> Double { light[(row + dy) * width + column + dx] }
                // Rows count downwards, `up` does not.
                across[row * width + column] = (v(1, -1) + 2 * v(1, 0) + v(1, 1) - v(-1, -1) - 2 * v(-1, 0) - v(-1, 1)) / 8
                up[row * width + column] = (v(-1, -1) + 2 * v(0, -1) + v(1, -1) - v(-1, 1) - 2 * v(0, 1) - v(1, 1)) / 8
            }
        }
        var leans = [Double](repeating: .nan, count: light.count), all = 0.0
        let reach = 5
        for row in reach + 1..<height - reach - 1 {
            for column in 2..<width - 2 {
                let i = row * width + column, strength = hypot(across[i], up[i])
                guard strength > 0.02 else { continue }
                all += min(strength, 0.1)
                guard abs(up[i]) < abs(across[i]) * 0.6 else { continue }
                // One pixel is too coarse for a direction: use a short piece of the edge.
                var squares = 0.0, products = 0.0
                for step in -reach...reach {
                    for side in -1...1 {
                        let k = i + step * width + side
                        squares += across[k] * across[k]
                        products += across[k] * up[k]
                    }
                }
                let lean = -products / squares
                guard abs(lean) < 0.45 else { continue }
                leans[i] = lean
            }
        }
        // Walls and window frames run on straight. Grass, stones and people do not, and there are many more of them.
        var edges: [Edge] = []
        for row in 0..<height {
            for column in 0..<width {
                let i = row * width + column, lean = leans[i]
                guard !lean.isNaN else { continue }
                let same = [-12, -8, -4, 4, 8, 12].filter { up in
                    let y = row - up, x = Int((Double(column) + lean * Double(up)).rounded())
                    guard y >= 0, y < height, x >= 1, x < width - 1 else { return false }
                    return (-1...1).contains { abs(leans[y * width + x + $0] - lean) < 0.05 }
                }
                guard same.count >= 5 else { continue }
                edges.append(Edge(x: (Double(column) + 0.5 - Double(width) / 2) / unit, y: (Double(height) / 2 - Double(row) - 0.5) / unit, lean: lean, weight: min(hypot(across[i], up[i]), 0.1)))
            }
        }
        // Without many upright edges there is no building.
        guard edges.count > 600, edges.reduce(0, { $0 + $1.weight }) > all * 0.025 else { return nil }
        return solve(edges)
    }

    /// All walls that meet in one point follow `lean = a + b * (x - lean * y)`. `b` is the perspective, `a` the tilt of the camera.
    static func solve(_ edges: [Edge]) -> Correction? {
        var seed: UInt64 = 88_172_645_463_325_252
        func random(_ n: Int) -> Int { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Int(seed % UInt64(n)) }
        func miss(_ e: Edge, _ a: Double, _ b: Double) -> Double { abs(e.lean - a - b * (e.x - e.lean * e.y)) }
        let some = edges.count > 6000 ? (0..<6000).map { _ in edges[random(edges.count)] } : edges
        let total = some.reduce(0) { $0 + $1.weight }
        var best = (a: 0.0, b: 0.0, score: 0.0)
        for _ in 0..<500 {
            let p = some[random(some.count)], q = some[random(some.count)]
            let u = p.x - p.lean * p.y, v = q.x - q.lean * q.y
            guard abs(u - v) > 0.25 else { continue }
            let b = (p.lean - q.lean) / (u - v), a = p.lean - b * u
            guard abs(b) < 0.45, abs(a) < 0.16 else { continue }
            let score = some.reduce(0) { $0 + (miss($1, a, b) < 0.02 ? $1.weight : 0) }
            if score > best.score { best = (a, b, score) }
        }
        // Buildings reach 0.36 and more, things on a table 0.19.
        guard best.score > total * 0.33 else { return nil }
        // Fit all edges that agree.
        for _ in 0..<4 {
            var w = 0.0, su = 0.0, sl = 0.0, suu = 0.0, sul = 0.0
            for e in some where miss(e, best.a, best.b) < 0.025 { let u = e.x - e.lean * e.y; w += e.weight; su += e.weight * u; sl += e.weight * e.lean; suu += e.weight * u * u; sul += e.weight * u * e.lean }
            let spread = w * suu - su * su
            // Edges in one narrow place say nothing about the perspective.
            guard w > 0, spread / (w * w) > 0.015 else { return nil }
            best.b = (w * sul - su * sl) / spread
            best.a = (sl - best.b * su) / w
        }
        // Seen from very close below, the slider ends before the walls are parallel. That still helps.
        guard abs(best.b) < 0.5 else { return nil }
        let vertical = min(max(best.b / 0.35 * 100, -100), 100), straighten = -atan(best.a) * 180 / .pi
        guard abs(straighten) <= 9, abs(vertical) >= 3 || abs(straighten) >= 0.3 else { return nil }
        return Correction(vertical: (vertical * 10).rounded() / 10, straighten: (straighten * 100).rounded() / 100)
    }
}
