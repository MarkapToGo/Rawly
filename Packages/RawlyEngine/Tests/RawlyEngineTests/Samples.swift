import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import RawlyEngine

/// Generated test photos. No real photos live in this repository.
enum Samples {
    static let engine = RenderEngine.shared
    static func preset(_ id: String) -> Preset { Preset.builtIn.first { $0.id == id }! }

    static func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "rawly-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Scene with a sky ramp, dark ground, color patches and fine texture. Linear values, y down.
    static func scene(_ u: Double, _ v: Double) -> SIMD3<Double> {
        if v < 0.45 {
            let g = 0.25 + 0.7 * (1 - v / 0.45)
            return SIMD3(g * 0.75, g * 0.88, g)
        }
        if v < 0.6 {
            let patches: [SIMD3<Double>] = [[0.6, 0.1, 0.08], [0.1, 0.4, 0.1], [0.06, 0.1, 0.45], [0.55, 0.36, 0.26], [0.18, 0.18, 0.18], [0.7, 0.6, 0.1]]
            return patches[min(Int(u * 6), 5)]
        }
        let wave = 0.5 + 0.5 * sin(u * 160) * sin(v * 160)
        return SIMD3(0.05, 0.045, 0.035) * (0.3 + 1.6 * u) * (0.6 + 0.8 * wave)
    }

    static func base(width: Int, height: Int, headroom: CGFloat = 1, fullWidth: Int? = nil, color: (Double, Double) -> SIMD3<Double> = scene) -> BaseImage {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let c = color((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height))
                for i in 0..<3 { pixels[(y * width + x) * 4 + i] = Float(c[i]) }
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        let image = CIImage(bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: Pipeline.workingSpace)
        let full = CGFloat(fullWidth ?? width)
        let scale = CGFloat(width) / full
        return BaseImage(image: image, scale: scale, fullSize: CGSize(width: full, height: CGFloat(height) / scale), headroom: headroom)
    }

    static func pixels(_ image: CIImage) -> [SIMD4<Float>] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var out = [SIMD4<Float>](repeating: .zero, count: w * h)
        engine.context.render(image, toBitmap: &out, rowBytes: w * 16, bounds: image.extent, format: .RGBAf, colorSpace: Pipeline.workingSpace)
        return out
    }

    static func jpeg(in folder: URL, width: Int = 1200, height: Int = 800, orientation: Int = 1) throws -> URL {
        let url = folder.appending(path: "sample.jpg")
        let cg = engine.context.createCGImage(base(width: width, height: height).image, from: CGRect(x: 0, y: 0, width: width, height: height),
                                              format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3))!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg, [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 20.0, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 1.8],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"],
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw PhotoError.renderFailed }
        return url
    }

    /// A minimal uncompressed Bayer DNG.
    static func dng(in folder: URL, width: Int = 1024, height: Int = 768) throws -> URL {
        var strip = [UInt16](repeating: 0, count: width * height)
        strip.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: height) { y in
                for x in 0..<width {
                    let c = scene(Double(x) / Double(width), Double(y) / Double(height))
                    let channel = (y % 2) + (x % 2) // RGGB
                    out[y * width + x] = UInt16(min(max(c[channel], 0), 1) * 15000 + 512)
                }
            }
        }
        var entries: [(UInt16, UInt16, UInt32, [UInt8])] = []
        func bytes<T: FixedWidthInteger>(_ v: [T]) -> [UInt8] { v.flatMap { n in withUnsafeBytes(of: n.littleEndian) { Array($0) } } }
        func short(_ tag: UInt16, _ v: [UInt16]) { entries.append((tag, 3, UInt32(v.count), bytes(v))) }
        func long(_ tag: UInt16, _ v: UInt32) { entries.append((tag, 4, 1, bytes([v]))) }
        func byte(_ tag: UInt16, _ v: [UInt8]) { entries.append((tag, 1, UInt32(v.count), v)) }
        func text(_ tag: UInt16, _ s: String) { let v = Array(s.utf8) + [0]; entries.append((tag, 2, UInt32(v.count), v)) }
        long(254, 0); long(256, UInt32(width)); long(257, UInt32(height)); short(258, [16]); short(259, [1]); short(262, [32803])
        text(271, "Rawly"); text(272, "Generated"); long(273, 0); short(274, [1]); short(277, [1]); long(278, UInt32(height))
        long(279, UInt32(strip.count * 2)); short(284, [1]); short(33421, [2, 2]); byte(33422, [0, 1, 1, 2])
        byte(50706, [1, 4, 0, 0]); byte(50707, [1, 1, 0, 0]); text(50708, "Rawly Generated"); short(50714, [512]); short(50717, [15512])
        let matrix: [Double] = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570]
        entries.append((50721, 10, 9, bytes(matrix.flatMap { [Int32($0 * 10000), 10000] })))
        entries.append((50728, 5, 3, bytes([UInt32](repeating: 1, count: 6))))
        short(50778, [21])

        var extra: [UInt8] = []
        let extraStart = 8 + 2 + entries.count * 12 + 4
        let total = entries.reduce(0) { $0 + ($1.3.count > 4 ? ($1.3.count + 1) / 2 * 2 : 0) }
        var file: [UInt8] = [0x49, 0x49, 42, 0, 8, 0, 0, 0] + bytes([UInt16(entries.count)])
        for (tag, type, count, var value) in entries {
            if tag == 273 { value = bytes([UInt32(extraStart + total)]) }
            file += bytes([tag, type]) + bytes([count])
            if value.count > 4 {
                file += bytes([UInt32(extraStart + extra.count)])
                extra += value + (value.count % 2 == 1 ? [0] : [])
            } else {
                file += value + [UInt8](repeating: 0, count: 4 - value.count)
            }
        }
        file += [0, 0, 0, 0] + extra
        var data = Data(file)
        strip.withUnsafeBytes { data.append(contentsOf: $0) }
        let url = folder.appending(path: "sample.dng")
        try data.write(to: url)
        return url
    }
}
