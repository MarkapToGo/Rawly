import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Finds the sky. The system's model draws the area around a point; this chooses the points and judges whether the result can be sky.
enum SkyFinder {
    static func find(in photo: CGImage, engine: RenderEngine) async throws -> Matte {
        guard let small = Small(photo) else { throw AreaFinder.Failure.nothingFound }
        var parts: [Matte] = [], sky: Matte?, tries = 0
        for seed in small.seeds() where tries < 5 {
            // A building or a tree can split the sky into parts. What is already found needs no second look.
            if let sky, sky.pixels[min(Int(seed.y * Double(sky.height)), sky.height - 1) * sky.width + min(Int(seed.x * Double(sky.width)), sky.width - 1)] > 100 { continue }
            tries += 1
            do {
                let part = try await AreaFinder.segment(.init(seedPoint: NormalizedPoint(x: seed.x, y: 1 - seed.y)), photo, engine: engine)
                guard small.canBeSky(part) else { continue }
                parts.append(part)
                sky = Matte(width: part.width, height: part.height, pixels: parts.dropFirst().reduce(parts[0].pixels) { sum, next in zip(sum, next.pixels).map { max($0, $1) } })
            } catch AreaFinder.Failure.nothingFound { continue }
        }
        guard let sky else { throw AreaFinder.Failure.nothingFound }
        return withoutIslands(sky)
    }

    /// Sky is not below its own horizon. Such spots are light clothes or windows.
    static func withoutIslands(_ sky: Matte) -> Matte {
        let width = sky.width, count = sky.pixels.count
        var label = [Int32](repeating: 0, count: count), areas: [(size: Int, top: Int, rows: [Int])] = []
        for start in 0..<count where sky.pixels[start] > 20 && label[start] == 0 {
            let id = Int32(areas.count + 1)
            var stack = [start], size = 0, top = sky.height, rows = [Int](repeating: 0, count: sky.height)
            label[start] = id
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                size += 1; top = min(top, y); rows[y] += 1
                for (next, isInside) in [(i - 1, x > 0), (i + 1, x < width - 1), (i - width, y > 0), (i + width, y < sky.height - 1)] where isInside && sky.pixels[next] > 20 && label[next] == 0 { label[next] = id; stack.append(next) }
            }
            areas.append((size, top, rows))
        }
        guard areas.count > 1, let main = areas.max(by: { $0.size < $1.size }) else { return sky }
        // Almost all of the largest part lies above this row.
        var above = 0, horizon = sky.height
        for (y, n) in main.rows.enumerated() { above += n; if above * 1000 >= main.size * 995 { horizon = y; break } }
        let gone = areas.map { $0.top > horizon && $0.size * 50 < main.size }
        guard gone.contains(true) else { return sky }
        return Matte(width: width, height: sky.height, pixels: sky.pixels.indices.map { label[$0] > 0 && gone[Int(label[$0]) - 1] ? 0 : sky.pixels[$0] })
    }

    static func drawing(in shape: MaskShape, base: BaseImage, engine: RenderEngine) -> Double {
        guard case .area(_, _, let data) = shape, let mask = CIImage(data: data, options: [.colorSpace: NSNull()]), let photo = try? AreaFinder.photo(base, engine: engine), let small = Small(photo) else { return 0 }
        return small.drawing(in: AreaFinder.matte(mask, width: small.width, height: small.height, engine: engine, rim: 0))
    }

    /// A small copy of the photo, first row at the top.
    struct Small {
        let width: Int, height: Int
        let colors: [SIMD3<Float>]

        init?(_ photo: CGImage) {
            let factor = min(160 / Double(max(photo.width, photo.height)), 1)
            width = max(Int(Double(photo.width) * factor), 1)
            height = max(Int(Double(photo.height) * factor), 1)
            guard width > 24, height > 24 else { return nil }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.flush()
            colors = (0..<width * height).map { SIMD3(Float(bytes[$0 * 4]), Float(bytes[$0 * 4 + 1]), Float(bytes[$0 * 4 + 2])) / 255 }
        }

        /// Places along the top and the upper sides, the calmest first. 0...1 with the origin at the top left.
        func seeds() -> [CGPoint] {
            let places = [0.05, 0.2, 0.35, 0.5, 0.65, 0.8, 0.95].map { CGPoint(x: $0, y: 0.05) } + [CGPoint(x: 0.03, y: 0.3), CGPoint(x: 0.97, y: 0.3)]
            return places.compactMap { place -> (CGPoint, Float)? in
                let x = min(max(Int(place.x * Double(width)), 3), width - 4), y = min(max(Int(place.y * Double(height)), 3), height - 4)
                var sum = SIMD3<Float>.zero, squares = SIMD3<Float>.zero
                for row in y - 3...y + 3 { for column in x - 3...x + 3 { let c = colors[row * width + column]; sum += c; squares += c * c } }
                let mean = sum / 49, unrest = (squares / 49 - mean * mean).sum()
                guard unrest < 0.02, mean.y < max(mean.x, mean.z) + 0.04 else { return nil }
                return (place, unrest)
            }.sorted { $0.1 < $1.1 }.map(\.0)
        }

        /// How much there is to bring out in the sky, 0...1. An even white sky would only turn gray.
        func drawing(in matte: Matte) -> Double {
            var sum = Float(0), squares = Float(0), chroma = Float(0), count = Float(0)
            for y in 0..<height {
                for x in 0..<width where matte.pixels[y * matte.height / height * matte.width + x * matte.width / width] > 200 {
                    let c = colors[y * width + x], light = (c * SIMD3(0.3, 0.59, 0.11)).sum()
                    sum += light; squares += light * light; chroma += c.max() - c.min(); count += 1
                }
            }
            guard count > 0 else { return 0 }
            let mean = sum / count, spread = max(squares / count - mean * mean, 0).squareRoot()
            return Double(min(max((spread * 1.2 + chroma / count - 0.12) / 0.16, 0), 1))
        }

        func canBeSky(_ matte: Matte) -> Bool {
            var sky = SIMD3<Float>.zero, ground = sky, count = Float(0), upper = Float(0), top = 0, bottom = 0
            for y in 0..<height {
                for x in 0..<width {
                    let isInside = matte.pixels[y * matte.height / height * matte.width + x * matte.width / width] > 127, color = colors[y * width + x]
                    guard isInside else { ground += color; continue }
                    sky += color
                    count += 1
                    if y < height / 2 { upper += 1 }
                    if y < 3 { top += 1 }
                    if y >= height - 3 { bottom += 1 }
                }
            }
            let rest = Float(width * height) - count
            guard count > 0, rest > 0, upper / count > 0.5, top > 0, bottom < width * 3 / 5 else { return false }
            sky /= count
            ground /= rest
            let weights = SIMD3<Float>(0.3, 0.59, 0.11)
            // Brighter than the rest or blue, and never green.
            let isBright = (sky * weights).sum() > (ground * weights).sum() + 0.04, isBlue = sky.z > sky.x + 0.02 && sky.z >= sky.y
            return (isBright || isBlue) && sky.y < max(sky.x, sky.z) + 0.03
        }
    }
}
