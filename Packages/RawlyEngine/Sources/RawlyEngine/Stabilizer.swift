import AVFoundation
import CoreImage
import Foundation
import Synchronization

/// How a clip moves: calmer, and slower or faster.
public struct Motion: Codable, Hashable, Sendable {
    /// 0...100
    public var stabilization = 0.0
    /// 1 is the original, 0.25 four times slower, 2 twice as fast.
    public var speed = 1.0
    public init() {}
    var isIdentity: Bool { stabilization == 0 && speed == 1 }
}

/// The way of the camera through a clip. Lengths are parts of the width of the frame, y goes up, angles are radians.
public struct CameraPath: Sendable {
    struct Place: Sendable, Equatable { var x = 0.0, y = 0.0, angle = 0.0 }
    var times: [Double] = []
    var places: [Place] = []
    /// Index of the first frame after a cut. The shots are calmed separately.
    var cuts: [Int] = []
    /// Height of the frame divided by its width.
    var aspect = 1.0

    /// What to do with every frame, and how much all of them are enlarged so that no border shows.
    struct Plan: Sendable { var times: [Double], moves: [Place], zoom: Double }

    func plan(strength: Double) -> Plan {
        let limit = 1 + 0.25 * strength / 100
        guard strength > 0, places.count > 2, let first = times.first, let last = times.last, last > first else { return Plan(times: times, moves: places.map { _ in Place() }, zoom: 1) }
        let step = (last - first) / Double(times.count - 1)
        var sigma = 0.2 + 1.3 * strength / 100
        while true {
            var moves = difference(sigma: sigma / step), zoom = moves.map(needed).max() ?? 1
            // Too much of the frame would be lost: follow the camera more closely instead.
            if sigma < 0.05 { while zoom > limit { moves = moves.map { Place(x: $0.x * 0.9, y: $0.y * 0.9, angle: $0.angle * 0.9) }; zoom = moves.map(needed).max() ?? 1 } }
            if zoom <= limit { return Plan(times: times, moves: moves, zoom: zoom) }
            sigma *= 0.85
        }
    }

    private func needed(_ p: Place) -> Double {
        let turn = abs(p.angle)
        return 1.001 / max(min(1 - 2 * abs(p.x) - turn * aspect, 1 - (2 * abs(p.y) + turn) / aspect), 0.01)
    }

    /// Distance from a line through the neighbors. Unlike an average it keeps calm pans as they are, also at both ends.
    private func difference(sigma: Double) -> [Place] {
        var result = places
        let reach = max(Int(sigma * 3), 1), weights = (0...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        for (start, end) in zip([0] + cuts, cuts + [places.count]) {
            for i in start..<end {
                var sum = Place(), slope = Place(), total = 0.0, first = 0.0, second = 0.0
                for j in max(i - reach, start)...min(i + reach, end - 1) {
                    let w = weights[abs(i - j)], p = places[j], d = Double(j - i)
                    slope.x += p.x * w * d; slope.y += p.y * w * d; slope.angle += p.angle * w * d; first += w * d; second += w * d * d
                    sum.x += p.x * w; sum.y += p.y * w; sum.angle += p.angle * w; total += w
                }
                let share = total * second - first * first
                func line(_ sum: Double, _ slope: Double) -> Double { share > 1e-9 ? (second * sum - first * slope) / share : sum / total }
                result[i] = Place(x: places[i].x - line(sum.x, slope.x), y: places[i].y - line(sum.y, slope.y), angle: places[i].angle - line(sum.angle, slope.angle))
            }
        }
        return result
    }
}

extension CameraPath.Plan {
    func move(at time: Double) -> CameraPath.Place {
        guard let after = times.firstIndex(where: { $0 >= time - 1e-4 }) else { return moves.last ?? .init() }
        guard after > 0, times[after] - time > 1e-4 else { return moves[after] }
        let t = (time - times[after - 1]) / max(times[after] - times[after - 1], 1e-6), a = moves[after - 1], b = moves[after]
        return .init(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, angle: a.angle + (b.angle - a.angle) * t)
    }

    /// `image` starts at zero.
    func apply(to image: CIImage, at time: Double) -> CIImage {
        let e = image.extent, m = move(at: time)
        let t = CGAffineTransform(translationX: -e.midX, y: -e.midY).concatenating(.init(rotationAngle: m.angle)).concatenating(.init(translationX: m.x * e.width, y: m.y * e.width))
            .concatenating(.init(scaleX: zoom, y: zoom)).concatenating(.init(translationX: e.midX, y: e.midY))
        return image.clampedToExtent().transformed(by: t).cropped(to: e)
    }
}

public enum Stabilizer {
    private static let known = Mutex<[(asset: ObjectIdentifier, path: CameraPath)]>([])

    static func path(of source: VideoSource) -> CameraPath? { known.withLock { $0.first { $0.asset == ObjectIdentifier(source.asset) }?.path } }

    /// Watches the whole clip once. The result stays in memory until the app closes.
    @discardableResult
    public static func analyze(_ source: VideoSource, engine: RenderEngine = .shared, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CameraPath {
        if let path = path(of: source) { return path }
        guard let track = try await source.asset.loadTracks(withMediaType: .video).first else { throw VideoSource.Failure.noVideo }
        let transform = try await track.load(.preferredTransform), natural = try await track.load(.naturalSize)
        let reader = try AVAssetReader(asset: source.asset), factor = min(480 / max(natural.width, natural.height), 1)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                                                                             kCVPixelBufferWidthKey as String: Int(natural.width * factor / 2) * 2, kCVPixelBufferHeightKey as String: Int(natural.height * factor / 2) * 2])
        let frames = reader.outputProvider(for: output)
        try reader.start()
        var path = CameraPath(), last: Aligner.Gray?, place = CameraPath.Place()
        path.aspect = source.size.height / source.size.width
        while let sample = try await frames.next() {
            try Task.checkCancellation()
            guard case .pixelBuffer(let buffer) = sample.content else { continue }
            let time = sample.presentationTimeStamp.seconds
            let gray = autoreleasepool { () -> Aligner.Gray in
                // The transform of the track counts from the top, Core Image from the bottom.
                let image = buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }, flip = CGAffineTransform(scaleX: 1, y: -1), turned = image.transformed(by: flip.concatenating(transform).concatenating(flip))
                return Aligner.gray(turned, width: 256, engine: engine)
            }
            if let last {
                if let step = Self.step(last, gray) { place.x += step.x; place.y += step.y; place.angle += step.angle } else { path.cuts.append(path.places.count) }
            }
            path.times.append(time)
            path.places.append(place)
            last = gray
            progress(min(time / max(source.duration.seconds, 0.01), 1))
        }
        known.withLock { if $0.count >= 4 { $0.removeFirst() }; $0.append((ObjectIdentifier(source.asset), path)) }
        return path
    }

    /// Movement from one frame to the next. `nil` after a cut.
    static func step(_ a: Aligner.Gray, _ b: Aligner.Gray) -> CameraPath.Place? {
        let whole = Aligner.move(a, b, reach: (0.12, 0.12))
        guard whole.likeness > 0.3 else { return nil }
        // Nine places tell a turn from a move, and people walking by from the camera.
        let w = Double(a.width), h = Double(a.height), size = Int(min(w, h) * 0.3), sx = Int((whole.x * w).rounded()), sy = Int((whole.y * w).rounded())
        var found: [(p: SIMD2<Double>, d: SIMD2<Double>)] = []
        for row in 0..<3 { for column in 0..<3 {
            let cx = Int(w * (0.2 + 0.3 * Double(column))), cy = Int(h * (0.2 + 0.3 * Double(row))), x = min(max(cx - size / 2, 0), a.width - size), y = min(max(cy - size / 2, 0), a.height - size)
            let bx = min(max(x - sx, 0), b.width - size), by = min(max(y - sy, 0), b.height - size)
            let pa = part(a, x, y, size), pb = part(b, bx, by, size)
            var best = (x: 0, y: 0, value: -1.0)
            for dy in -4...4 { for dx in -4...4 { let v = Aligner.likeness(pa, pb, dx, dy, minimum: 0.5); if v > best.value { best = (dx, dy, v) } } }
            guard best.value > 0.5, abs(best.x) < 4, abs(best.y) < 4 else { continue }
            func fine(_ l: Double, _ r: Double) -> Double { let d = l - 2 * best.value + r; return d < -1e-9 ? min(max((l - r) / (2 * d), -0.5), 0.5) : 0 }
            let fx = fine(Aligner.likeness(pa, pb, best.x - 1, best.y, minimum: 0.4), Aligner.likeness(pa, pb, best.x + 1, best.y, minimum: 0.4))
            let fy = fine(Aligner.likeness(pa, pb, best.x, best.y - 1, minimum: 0.4), Aligner.likeness(pa, pb, best.x, best.y + 1, minimum: 0.4))
            found.append((SIMD2(Double(x + size / 2) - w / 2, h / 2 - Double(y + size / 2)), SIMD2(Double(x - bx + best.x) + fx, -(Double(y - by + best.y) + fy))))
        } }
        guard found.count >= 4 else { return .init(x: whole.x, y: -whole.y) }
        var used = found, result = CameraPath.Place()
        for round in 0..<3 {
            let n = Double(used.count), p = used.map(\.p).reduce(.zero, +) / n, d = used.map(\.d).reduce(.zero, +) / n
            var cross = 0.0, square = 0.0
            for u in used { let q = u.p - p, e = u.d - d; cross += q.x * e.y - q.y * e.x; square += (q * q).sum() }
            let angle = square > 0 ? cross / square : 0
            // The move of the middle of the frame.
            result = .init(x: (d.x + angle * p.y) / w, y: (d.y - angle * p.x) / w, angle: angle)
            func miss(_ u: (p: SIMD2<Double>, d: SIMD2<Double>)) -> Double { let e = u.d - SIMD2(result.x * w - angle * u.p.y, result.y * w + angle * u.p.x); return (e * e).sum().squareRoot() }
            let misses = used.map(miss).sorted(), limit = max(misses[misses.count / 2] * 2.5, 0.35), kept = used.filter { miss($0) <= limit }
            if round == 2 || kept.count < 4 || kept.count == used.count { break }
            used = kept
        }
        return result
    }

    private static func part(_ g: Aligner.Gray, _ x: Int, _ y: Int, _ size: Int) -> Aligner.Gray {
        var v: [Float] = [], w: [Float] = []
        v.reserveCapacity(size * size); w.reserveCapacity(size * size)
        for row in y..<(y + size) { let i = row * g.width + x; v += g.values[i..<(i + size)]; w += g.weights[i..<(i + size)] }
        return Aligner.Gray(width: size, height: size, values: v, weights: w)
    }
}
