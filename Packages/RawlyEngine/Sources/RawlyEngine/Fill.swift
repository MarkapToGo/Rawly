import CoreImage
import CoreML
import ImageIO
import Vision

/// New background for a removed person or object. It is stored with the edit, so it looks the same everywhere, also where the model does not run.
public struct Fill: Codable, Hashable, Sendable {
    /// Part of the photo before the crop, origin at the bottom left.
    public var region: CGRect
    /// The whole region with the new background, HEIC in Display P3.
    public var picture: Data
    /// What to cover, gray PNG over the region.
    public var mask: Data

    public init(region: CGRect, picture: Data, mask: Data) { self.region = region; self.picture = picture; self.mask = mask }

    init?(region: CGRect, picture: CIImage, mask: Matte, engine: RenderEngine) {
        guard let mask = mask.data, let data = Self.encode(picture, engine: engine) else { return nil }
        self.init(region: region, picture: data, mask: mask)
    }

    private static func encode(_ picture: CIImage, engine: RenderEngine) -> Data? {
        engine.context.heifRepresentation(of: picture, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.8])
    }

    /// Half the size, for photos with many removed things.
    public func reduced(engine: RenderEngine) -> Fill? {
        guard let image = CIImage(data: picture), image.extent.width > 300 else { return nil }
        let size = CGRect(x: 0, y: 0, width: (image.extent.width / 2).rounded(), height: (image.extent.height / 2).rounded())
        let small = image.clampedToExtent().transformed(by: .init(scaleX: size.width / image.extent.width, y: size.height / image.extent.height), highQualityDownsample: true).cropped(to: size)
        return Self.encode(small, engine: engine).map { Fill(region: region, picture: $0, mask: mask) }
    }
}

/// What is selected, in gray values. The first row is the top.
public struct Matte: Hashable, Sendable {
    public let width: Int, height: Int
    public let pixels: [UInt8]

    /// Around everything selected, 0...1 with the origin at the bottom left.
    public var bounds: CGRect? {
        var x = (width, -1), y = (height, -1)
        for row in 0..<height {
            for column in 0..<width where pixels[row * width + column] > 100 { x = (min(x.0, column), max(x.1, column)); y = (min(y.0, row), max(y.1, row)) }
        }
        guard x.1 >= 0 else { return nil }
        let w = Double(width), h = Double(height)
        return CGRect(x: Double(x.0) / w, y: 1 - Double(y.1 + 1) / h, width: Double(x.1 - x.0 + 1) / w, height: Double(y.1 - y.0 + 1) / h)
    }

    /// Around what is selected in a part of the photo.
    func bounds(in part: CGRect) -> CGRect? {
        let left = max(Int((part.minX * Double(width)).rounded(.down)), 0), right = min(Int((part.maxX * Double(width)).rounded(.up)), width)
        let top = max(Int(((1 - part.maxY) * Double(height)).rounded(.down)), 0), bottom = min(Int(((1 - part.minY) * Double(height)).rounded(.up)), height)
        guard left < right, top < bottom else { return nil }
        var x = (width, -1), y = (height, -1)
        for row in top..<bottom { for column in left..<right where pixels[row * width + column] > 100 { x = (min(x.0, column), max(x.1, column)); y = (min(y.0, row), max(y.1, row)) } }
        guard x.1 >= 0 else { return nil }
        let w = Double(width), h = Double(height)
        return CGRect(x: Double(x.0) / w, y: 1 - Double(y.1 + 1) / h, width: Double(x.1 - x.0 + 1) / w, height: Double(y.1 - y.0 + 1) / h)
    }

    /// Both together. Different sizes stay as they are.
    public func union(_ other: Matte) -> Matte {
        guard other.width == width, other.height == height else { return self }
        var result = pixels
        for i in result.indices { result[i] = max(result[i], other.pixels[i]) }
        return Matte(width: width, height: height, pixels: result)
    }

    /// All of one photo together.
    public static func union(_ mattes: [Matte]) -> Matte? {
        guard let first = mattes.first else { return nil }
        var result = first.pixels
        for matte in mattes.dropFirst() where matte.pixels.count == result.count { for i in result.indices where matte.pixels[i] > result[i] { result[i] = matte.pixels[i] } }
        return Matte(width: first.width, height: first.height, pixels: result)
    }

    /// Without narrow gaps, and a little longer at the lower end, where shadows begin. Both as parts of the long edge.
    func closed(_ gap: Double, below: Double) -> Matte {
        let long = Double(max(width, height)), reach = Int((long * gap).rounded()), down = Int((long * below).rounded())
        guard reach > 0 else { return self }
        /// `true` where one or all of the pixels from `-before` to `after` are. Outside counts as the pixel at the border.
        func slide(_ map: [Bool], isRow: Bool, _ before: Int, _ after: Int, all: Bool) -> [Bool] {
            let count = isRow ? width : height, lines = isRow ? height : width, step = isRow ? 1 : width, start = isRow ? width : 1
            var result = map
            for line in 0..<lines {
                func at(_ i: Int) -> Int { map[line * start + min(max(i, 0), count - 1) * step] ? 1 : 0 }
                var sum = (-before...after).reduce(0) { $0 + at($1) }
                for i in 0..<count {
                    result[line * start + i * step] = all ? sum == before + after + 1 : sum > 0
                    sum += at(i + after + 1) - at(i - before)
                }
            }
            return result
        }
        var map = pixels.map { $0 > 100 }
        for all in [false, true] { for isRow in [true, false] { map = slide(map, isRow: isRow, reach, reach, all: all) } }
        if down > 0 { map = slide(map, isRow: false, down, 0, all: false) }
        return Matte(width: width, height: height, pixels: zip(pixels, map).map { $1 ? 255 : $0 })
    }

    /// `point` has its origin at the bottom left.
    public func contains(_ point: CGPoint) -> Bool {
        let x = Int(point.x * Double(width)), y = Int((1 - point.y) * Double(height))
        return x >= 0 && y >= 0 && x < width && y < height && pixels[y * width + x] > 100
    }

    public var data: Data? { MaskRenderer.encode(pixels, width: width, height: height) }

    var image: CIImage {
        CIImage(bitmapData: Data(pixels), bytesPerRow: width, size: CGSize(width: width, height: height), format: .R8, colorSpace: nil)
    }

    /// How much of the other selection is part of this one.
    func share(of other: Matte) -> Double {
        guard other.width == width, other.height == height else { return 0 }
        var both = 0, all = 0
        for i in pixels.indices where other.pixels[i] > 100 { all += 1; if pixels[i] > 100 { both += 1 } }
        return all == 0 ? 0 : Double(both) / Double(all)
    }
}
