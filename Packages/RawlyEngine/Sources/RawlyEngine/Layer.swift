import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Synchronization

/// Something on top of the finished photo: another picture, text or a shape.
public struct Layer: Codable, Hashable, Sendable, Identifiable {
    /// sRGB, 0...1.
    public struct Color: Codable, Hashable, Sendable {
        public var red, green, blue: Double
        public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }
        public static let white = Color(red: 1, green: 1, blue: 1)
        var cgColor: CGColor { CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [red, green, blue, 1])! }
    }

    public struct Text: Codable, Hashable, Sendable {
        /// Fonts that are part of iOS and macOS.
        public enum Font: String, Codable, CaseIterable, Sendable {
            case system, modern, geometric, classic, elegant, script, typewriter
            var name: String? {
                switch self { case .system: nil; case .modern: "AvenirNext-DemiBold"; case .geometric: "Futura-Medium"; case .classic: "Baskerville"; case .elegant: "Didot"; case .script: "SnellRoundhand"; case .typewriter: "AmericanTypewriter" }
            }
            public func font(size: CGFloat) -> CTFont { name.map { CTFontCreateWithName($0 as CFString, size, nil) } ?? CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)! }
        }
        public enum Alignment: String, Codable, CaseIterable, Sendable { case left, center, right }
        public var string: String
        public var font = Font.system
        public var color = Color.white
        public var alignment = Alignment.center
        public var hasShadow = true
        public init(string: String) { self.string = string }
    }

    public struct Shape: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case rectangle, ellipse, triangle, star, line, arrow }
        public var kind: Kind
        public var color = Color.white
        public var isOutline = false
        /// Width of the outline, 0...100.
        public var line = 20.0
        /// Height divided by width.
        public var aspect: Double
        public init(kind: Kind) { self.kind = kind; aspect = kind == .line ? 0.06 : kind == .arrow ? 0.4 : 1 }
    }

    public enum Content: Codable, Hashable, Sendable {
        /// Name in the `PictureStore`.
        case picture(String)
        case text(Text)
        case shape(Shape)
    }

    public enum Blend: String, Codable, CaseIterable, Sendable {
        case normal, multiply, screen, overlay, softLight, darken, lighten, color, luminosity
        var index: Int { Self.allCases.firstIndex(of: self)! }
    }

    public var id: String
    public var content: Content
    public var blend = Blend.normal
    /// 0...100
    public var opacity = 100.0
    /// Middle of the layer in the cropped photo, 0...1, origin bottom left.
    public var x = 0.5, y = 0.5
    /// Width as a part of the width of the photo. For text it is the size of the letters.
    public var size: Double
    /// Degrees, clockwise.
    public var rotation = 0.0
    /// Only visible where the subject is not.
    public var isBehindSubject = false
    public var isHidden = false

    public init(id: String = UUID().uuidString, _ content: Content) {
        self.id = id; self.content = content
        size = switch content { case .picture: 0.5; case .text: 0.1; case .shape: 0.3 }
    }

    /// Size on a photo with this size, before the rotation. `nil` if the picture is missing.
    public func bounds(in photo: CGSize, store: PictureStore = .shared) -> CGSize? {
        let width = photo.width * size
        switch content {
        case .picture(let id): return store.image(id).map { CGSize(width: width, height: width * $0.extent.height / max($0.extent.width, 1)) }
        case .text(let text): let unit = LayerRenderer.measure(text); return CGSize(width: unit.width * width, height: unit.height * width)
        case .shape(let shape): return CGSize(width: width, height: width * shape.aspect)
        }
    }
}

enum LayerRenderer {
    /// Drawn text and shapes. What the last pictures on screen used always stays, so nothing is drawn again for every frame.
    final class Drawings: Sendable {
        struct Key: Hashable { var content: Layer.Content, width: Int }
        private struct Entry { var key: Key, layer: String, image: CIImage, used: Int }
        private struct State { var entries: [Entry] = [], round = 0, count = 0 }
        private let state = Mutex(State())
        /// In pixels, four bytes each: 160 MB.
        static let largest: CGFloat = 40_000_000
        /// The canvas, the picture before the edit and small previews take turns.
        private static let recent = 4

        static let shared = Drawings()

        var pixels: CGFloat { state.withLock { Self.pixels($0.entries) } }
        /// How often something was drawn.
        var count: Int { state.withLock { $0.count } }
        private static func pixels(_ entries: [Entry]) -> CGFloat { entries.reduce(0) { $0 + $1.image.extent.width * $1.image.extent.height } }

        func clear() { state.withLock { $0.entries = [] } }

        func image(_ key: Key) -> CIImage? {
            state.withLock { state in
                guard let i = state.entries.firstIndex(where: { $0.key == key }) else { return nil }
                state.entries[i].used = state.round
                return state.entries[i].image
            }
        }

        func add(_ image: CIImage, _ key: Key, layer: String) {
            state.withLock { state in
                // Earlier letters and colors of the same layer are not needed any more.
                state.entries.removeAll { $0.layer == layer && $0.key.content != key.content }
                state.entries.append(Entry(key: key, layer: layer, image: image, used: state.round))
                state.count += 1
            }
        }

        /// After each picture: removes the oldest drawings above the limit.
        func endRound() {
            state.withLock { state in
                while state.entries.count > 12 || Self.pixels(state.entries) > Self.largest {
                    guard let i = state.entries.indices.min(by: { state.entries[$0].used < state.entries[$1].used }), state.entries[i].used <= state.round - Self.recent else { break }
                    state.entries.remove(at: i)
                }
                state.round += 1
            }
        }
    }

    static func clearCaches() { Drawings.shared.clear() }

    /// `image` is the finished photo, already cropped. `matte` covers the subject.
    static func apply(_ layers: [Layer], to image: CIImage, matte: () -> CIImage?, store: PictureStore = .shared, drawings: Drawings = .shared) -> CIImage {
        defer { drawings.endRound() }
        var result = image, subject: CIImage?
        let extent = image.extent
        for layer in layers where !layer.isHidden && layer.opacity > 0 {
            guard let size = layer.bounds(in: extent.size, store: store), size.width > 0, size.height > 0, var top = picture(layer, size, store, drawings) else { continue }
            let e = top.extent, scale = size.width / e.width
            top = top.transformed(by: CGAffineTransform(translationX: -e.midX, y: -e.midY).concatenating(.init(scaleX: scale, y: size.height / e.height)).concatenating(.init(rotationAngle: -layer.rotation * .pi / 180))
                .concatenating(.init(translationX: extent.minX + layer.x * extent.width, y: extent.minY + layer.y * extent.height)), highQualityDownsample: scale < 0.6).cropped(to: extent)
            if layer.isBehindSubject {
                if subject == nil { subject = matte() }
                if let subject { top = Kernels.color("withoutSubject", extent, [top, subject]) }
            }
            result = Kernels.color("layer", extent, [result, top, CIVector(x: CGFloat(layer.blend.index), y: layer.opacity / 100)])
        }
        return result
    }

    private static func picture(_ layer: Layer, _ size: CGSize, _ store: PictureStore, _ drawings: Drawings) -> CIImage? {
        let content = layer.content
        if case .picture(let id) = content { return store.image(id) }
        // Drawn slightly larger in steps, so moving and resizing does not draw it again for every frame.
        let step = pow(1.3, (log(max(size.width, 32)) / log(1.3)).rounded(.up)), limit = min(6000 / size.width, 6000 / size.height)
        // Thin shapes are drawn larger, otherwise nothing is left of them.
        let factor = min(max(step / size.width, 8 / min(size.width, size.height)), limit)
        let width = max(Int(size.width * factor), 1), height = max(Int(size.height * factor), 1), key = Drawings.Key(content: content, width: width)
        if let known = drawings.image(key) { return known }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        switch content {
        case .picture: return nil
        case .text(let text): draw(text, in: context, rect)
        case .shape(let shape): draw(shape, in: context, rect)
        }
        guard let image = context.makeImage().map({ CIImage(cgImage: $0) }) else { return nil }
        drawings.add(image, key, layer: layer.id)
        return image
    }

    // MARK: Text

    /// Space around the letters for the shadow and for swinging letters, in letter sizes.
    private static let margin = 0.35

    private static func lines(_ text: Layer.Text, size: CGFloat) -> (lines: [(line: CTLine, width: CGFloat)], ascent: CGFloat, height: CGFloat) {
        let font = text.font.font(size: size)
        let lines = text.string.split(separator: "\n", omittingEmptySubsequences: false).map { part -> (CTLine, CGFloat) in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(part), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): text.color.cgColor]))
            return (line, CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        return (lines, CTFontGetAscent(font), (CTFontGetAscent(font) + CTFontGetDescent(font)) * 1.05)
    }

    /// Size for letters of size 1.
    static func measure(_ text: Layer.Text) -> CGSize {
        let all = lines(text, size: 100)
        return CGSize(width: max((all.lines.map(\.width).max() ?? 0) / 100, 0.3) + margin * 2, height: all.height * CGFloat(max(all.lines.count, 1)) / 100 + margin * 2)
    }

    private static func draw(_ text: Layer.Text, in context: CGContext, _ rect: CGRect) {
        let size = rect.width / measure(text).width, all = lines(text, size: size), inner = rect.width - 2 * margin * size
        if text.hasShadow { context.setShadow(offset: CGSize(width: 0, height: -0.03 * size), blur: 0.14 * size, color: CGColor(gray: 0, alpha: 0.55)) }
        // One shadow for all letters together.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        for (i, (line, width)) in all.lines.enumerated() {
            let free = inner - width, left: CGFloat = switch text.alignment { case .left: 0; case .center: free / 2; case .right: free }
            context.textPosition = CGPoint(x: margin * size + left, y: rect.height - margin * size - all.height * CGFloat(i) - all.ascent)
            CTLineDraw(line, context)
        }
        context.endTransparencyLayer()
    }

    // MARK: Shapes

    private static func draw(_ shape: Layer.Shape, in context: CGContext, _ rect: CGRect) {
        let short = min(rect.width, rect.height), line = shape.isOutline ? max(short * (0.01 + shape.line / 100 * 0.2), 1) : 0, gap = line / 2 + min(short / 8, 1), r = rect.insetBy(dx: gap, dy: gap), path = CGMutablePath()
        func add(_ points: [(Double, Double)]) { path.addLines(between: points.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) }); path.closeSubpath() }
        switch shape.kind {
        case .rectangle: path.addRect(r)
        case .ellipse: path.addEllipse(in: r)
        case .triangle: add([(0, 0), (1, 0), (0.5, 1)])
        case .star: add((0..<10).map { i in let a = Double(i) * .pi / 5, d = i % 2 == 0 ? 0.5 : 0.2; return (0.5 + sin(a) * d, 0.5 + cos(a) * d) })
        case .line: path.addRoundedRect(in: r, cornerWidth: min(r.height, r.width) / 2, cornerHeight: min(r.height, r.width) / 2)
        case .arrow: add([(0, 0.35), (0.62, 0.35), (0.62, 0), (1, 0.5), (0.62, 1), (0.62, 0.65), (0, 0.65)])
        }
        context.addPath(path)
        context.setLineJoin(.round)
        context.setLineWidth(line)
        context.setFillColor(shape.color.cgColor); context.setStrokeColor(shape.color.cgColor)
        if shape.isOutline { context.strokePath() } else { context.fillPath() }
    }
}

extension Recipe {
    /// Different pictures in the layers.
    public var layerPictures: Set<String> { Set(layers.compactMap { if case .picture(let id) = $0.content { id } else { nil } }) }

    /// A visible layer or the sky needs a picture that is only on another device. Saving would lose it.
    public func missesPictures(in store: PictureStore = .shared) -> Bool {
        layers.contains { layer in if case .picture(let id) = layer.content, !layer.isHidden, layer.opacity > 0 { !store.contains(id) } else { false } }
            || sky?.kind == .photo && sky?.picture.map { !store.contains($0) } ?? false
    }
}
