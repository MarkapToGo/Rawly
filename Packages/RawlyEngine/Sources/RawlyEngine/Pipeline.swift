import CoreImage
import CoreImage.CIFilterBuiltins
import simd

/// A decoded photo in the working space at some scale. The origin is at zero.
public struct BaseImage: @unchecked Sendable {
    public let image: CIImage
    /// Pixels of this image per pixel of the full photo.
    public let scale: CGFloat
    public let fullSize: CGSize
    /// Brightest value above SDR white. 1 means SDR.
    public let headroom: CGFloat
    /// 0 (far) ... 1 (near), any size, only in portrait photos.
    public internal(set) var depth: CIImage?
    /// The same photo without noise, see `Cleaner`.
    public internal(set) var clean: CIImage?
    /// Tells caches which decoded photo this is.
    let id = UUID()

    public init(image: CIImage, scale: CGFloat, fullSize: CGSize, headroom: CGFloat) {
        self.image = image; self.scale = scale; self.fullSize = fullSize; self.headroom = headroom
    }
}

/// Applies a recipe. Preview, export and later video all call this one function.
/// The order of the steps is documented in docs/color-pipeline.md.
public enum Pipeline {
    public static let workingSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    public struct Options: Sendable {
        /// Keep values above SDR white.
        public var hdr = false
        /// The crop tool shows the whole frame.
        public var showsFullFrame = false
        public var showsClipping = false
        /// Identifier of the mask to show in red.
        public var overlay: String?
        /// Stores a step in memory, for exports: otherwise Core Image computes everything before a mask several times.
        var store: (@Sendable (CIImage) -> CIImage)?
        /// Number of the video frame, so the grain moves.
        var frame = 0
        public init(hdr: Bool = false, showsFullFrame: Bool = false, showsClipping: Bool = false, overlay: String? = nil) {
            self.hdr = hdr; self.showsFullFrame = showsFullFrame; self.showsClipping = showsClipping; self.overlay = overlay
        }
    }

    public static func render(_ original: BaseImage, _ recipe: Recipe, _ options: Options = .init()) -> CIImage {
        let base = Retoucher.apply(recipe.retouch, to: original)
        var image = base.image
        if recipe.cleaning > 0 {
            if let clean = original.clean { image = Kernels.color("cleaned", image.extent, [image, original.image, clean, recipe.cleaning / 100]) }
            else {
                // Not computed yet, or not possible on this device: the filter is the next best.
                var stand = Recipe()
                stand[.noiseLuminance] = recipe.cleaning * 0.8; stand[.noiseColor] = recipe.cleaning
                image = denoise(image, stand, scale: base.scale)
            }
        }
        image = denoise(image, recipe, scale: base.scale)
        if let sky = recipe.sky { image = sky.apply(to: image, base: base) }
        if let portrait = recipe.portrait { image = portrait.apply(to: image) }
        image = tone(image, recipe, headroom: base.headroom)
        if !recipe.mixer.isIdentity { image = Kernels.lookup("mixer", image, recipe.mixer.table) }
        if !recipe.curves.isIdentity { image = Kernels.lookup("curves", image, recipe.curves.table) }
        if !recipe.grading.isIdentity {
            let g = recipe.grading
            image = Kernels.color("grading", image.extent, [image, g.shadows.vector, g.midtones.vector, g.highlights.vector, g.global.vector,
                                                            CIVector(x: g.blending / 100, y: g.balance / 100)])
        }
        image = detail(image, recipe, scale: base.scale)
        let masks = recipe.masks.filter(\.isActive)
        if !masks.isEmpty {
            image = local(options.store?(image) ?? image, masks, base)
            image = options.store?(image) ?? image
        }
        if let id = options.overlay, let mask = recipe.masks.first(where: { $0.id == id }) {
            image = Kernels.color("maskOverlay", image.extent, [image, MaskRenderer.matte(mask, base)])
        }
        if !options.hdr, base.headroom > 1.01 {
            let filter = CIFilter.toneMapHeadroom()
            filter.inputImage = image
            filter.sourceHeadroom = Float(base.headroom)
            filter.targetHeadroom = 1
            image = filter.outputImage ?? image
        }
        if !recipe.geometry.isIdentity {
            image = GeometryPlan(recipe.geometry, source: image.extent.size).apply(to: image, cropped: !options.showsFullFrame)
        }
        image = effects(image, recipe, scale: base.scale, frame: options.frame)
        if let background = recipe.background { image = background.apply(to: image, base: base, geometry: recipe.geometry, showsFullFrame: options.showsFullFrame) }
        if !recipe.layers.isEmpty, !options.showsFullFrame {
            image = layers(recipe, on: image, base: base)
        }
        if options.showsClipping {
            image = Kernels.color("clipping", image.extent, [image, options.hdr ? base.headroom : 1])
        }
        return image
    }

    /// `image` may be larger than the photo, after enlarging.
    static func layers(_ recipe: Recipe, on image: CIImage, base: BaseImage) -> CIImage {
        LayerRenderer.apply(recipe.layers, to: image, matte: {
            guard let subject = recipe.layerSubject else { return nil }
            var matte = MaskRenderer.stored(Mask(id: "layers", parts: [MaskPart(shape: subject)]), base)
            if !recipe.geometry.isIdentity { matte = GeometryPlan(recipe.geometry, source: base.image.extent.size).apply(to: matte, cropped: true) }
            let factor = image.extent.width / matte.extent.width
            return factor > 1.01 ? matte.clampedToExtent().transformed(by: .init(scaleX: factor, y: image.extent.height / matte.extent.height)).cropped(to: image.extent) : matte
        })
    }

    static func denoise(_ image: CIImage, _ r: Recipe, scale: CGFloat) -> CIImage {
        let luminance = r[.noiseLuminance] / 100, color = r[.noiseColor] / 100
        guard luminance > 0 || color > 0 else { return image }
        // Noise is a pixel effect: below one pixel there is nothing left to remove.
        let radius = max(6 * scale, 1)
        return Kernels.general("denoise", image.extent, reach: radius + 1,
                               [image.clampedToExtent(), CIVector(x: luminance, y: color), radius, CIVector(cgRect: image.extent)])
    }

    private static func tone(_ image: CIImage, _ r: Recipe, headroom: CGFloat) -> CIImage {
        let used: [Adjustment] = Adjustment.Group.light.adjustments + Adjustment.Group.color.adjustments + [.clarity, .dehaze]
        guard used.contains(where: { r[$0] != 0 }) else { return image }
        let v = { (a: Adjustment) in r[a] / 100 }
        let gains = WhiteBalance.gains(temperature: r[.temperature], tint: r[.tint]) * exp2(r[.exposure])
        let gainVector = CIVector(x: gains.x, y: gains.y, z: gains.z)

        let needsGuide = [.highlights, .shadows, .brilliance, .clarity, .dehaze].contains { r[$0] != 0 }
        let guide = needsGuide ? self.guide(image, gains: gainVector) : CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: image.extent)

        // Rolls off highlights softly once something pushes them up. Untouched photos stay untouched.
        let push = max(r[.exposure], 0) + max(v(.whites), 0) + max(v(.contrast), 0) + max(v(.highlights), 0)
        return Kernels.color("tone", image.extent, [
            image, guide, gainVector,
            CIVector(x: v(.highlights), y: v(.shadows), z: v(.whites), w: v(.blacks)),
            CIVector(x: v(.contrast), y: v(.brilliance), z: v(.clarity), w: v(.dehaze)),
            CIVector(x: v(.vibrance), y: v(.saturation), z: min(push, 1), w: headroom),
        ])
    }

    /// Edge-aware local brightness, always computed at the same size so preview and export agree.
    private static func guide(_ image: CIImage, gains: CIVector) -> CIImage {
        let long = max(image.extent.width, image.extent.height)
        // Never full size: without a scaling step Core Image reuses the photo's buffer for the statistics and corrupts it.
        let factor = min(768 / long, 0.5)
        let sigma = 0.012 * long * factor
        let small = image.clampedToExtent().transformed(by: .init(scaleX: factor, y: factor), highQualityDownsample: true)
        let rect = CGRect(x: 0, y: 0, width: (image.extent.width * factor).rounded(.up), height: (image.extent.height * factor).rounded(.up))
        let stats = Kernels.color("guideStats", rect, [small, gains]).clampedToExtent().applyingGaussianBlur(sigma: sigma)
        let line = Kernels.color("guideLine", rect, [stats]).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        return line.clampedToExtent().transformed(by: .init(scaleX: 1 / factor, y: 1 / factor)).cropped(to: image.extent)
    }

    private static func detail(_ image: CIImage, _ r: Recipe, scale: CGFloat) -> CIImage {
        let sharpening = r[.sharpening] / 100, texture = r[.texture] / 100
        guard sharpening != 0 || texture != 0 else { return image }
        let (fine, wide) = blurs(image, scale: scale)
        return Kernels.color("detail", image.extent, [image, fine, wide, CIVector(x: sharpening, y: texture)])
    }

    private static func blurs(_ image: CIImage, scale: CGFloat) -> (fine: CIImage, wide: CIImage) {
        let clamped = image.clampedToExtent()
        return (clamped.applyingGaussianBlur(sigma: 1.1 * scale).cropped(to: image.extent), clamped.applyingGaussianBlur(sigma: 5 * scale).cropped(to: image.extent))
    }

    /// All masks in one pass: every pixel gets the sum of the values of its masks. The time hardly depends on their number.
    private static func local(_ input: CIImage, _ masks: [Mask], _ base: BaseImage) -> CIImage {
        guard !masks.isEmpty else { return input }
        var image = input
        let extent = image.extent, nothing = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
        let mattes = masks.map { MaskRenderer.stored($0, base) }
        /// `nil` when no mask uses these sliders.
        func sum(_ values: (Mask) -> SIMD4<Double>) -> CIImage? {
            var result: CIImage?
            for (mask, matte) in zip(masks, mattes) {
                let v = values(mask)
                if v != .zero { result = Kernels.color("maskAdd", extent, [result ?? nothing, matte, CIVector(x: v.x, y: v.y, z: v.z, w: v.w)]) }
            }
            return result
        }
        let gains = sum { mask in
            let g = WhiteBalance.gains(temperature: mask[.temperature], tint: mask[.tint])
            return SIMD4(log2(g.x) + mask[.exposure], log2(g.y) + mask[.exposure], log2(g.z) + mask[.exposure], 0)
        }
        let light = sum { SIMD4($0[.highlights], $0[.shadows], $0[.whites], $0[.blacks]) / 100 }
        let mid = sum { SIMD4($0[.contrast], $0[.brilliance], $0[.clarity], $0[.dehaze]) / 100 }
        let color = sum { SIMD4($0[.vibrance] / 100, $0[.saturation] / 100, $0[.exposure], 0) }
        let extra = sum { SIMD4($0[.sharpening], $0[.texture], $0[.noiseLuminance], $0[.noiseColor]) / 100 }

        if let extra, masks.contains(where: { $0[.noiseLuminance] > 0 || $0[.noiseColor] > 0 }) {
            let radius = max(6 * base.scale, 1)
            image = Kernels.general("localDenoise", extent, reach: radius + 1, [image.clampedToExtent(), extra, radius, CIVector(cgRect: extent)])
        }
        if let gains { image = Kernels.color("localGain", extent, [image, gains]) }
        if light != nil || mid != nil || color != nil {
            let needsGuide = [Adjustment.highlights, .shadows, .brilliance, .clarity, .dehaze].contains { a in masks.contains { $0[a] != 0 } }
            let guide = needsGuide ? self.guide(image, gains: CIVector(x: 1, y: 1, z: 1)) : CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: extent)
            image = Kernels.color("localTone", extent, [image, guide, light ?? nothing, mid ?? nothing, color ?? nothing, base.headroom])
        }
        if let extra, masks.contains(where: { $0[.sharpening] != 0 || $0[.texture] != 0 }) {
            let (fine, wide) = blurs(image, scale: base.scale)
            image = Kernels.color("localDetail", extent, [image, fine, wide, extra])
        }
        return image
    }

    private static func effects(_ input: CIImage, _ r: Recipe, scale: CGFloat, frame: Int) -> CIImage {
        var image = input
        let extent = image.extent, long = max(extent.width, extent.height)
        // Up to 100 as ever, above it twice as fast, so the end of the slider is really strong.
        func strong(_ key: Adjustment) -> Double { let v = r[key] / 100; return v + max(v - 1, 0) }
        let lens = strong(.oldLens)
        if lens > 0 {
            // A simple lens: sharp in the middle, soft and with colored edges towards the corners.
            let soft = image.clampedToExtent().applyingGaussianBlur(sigma: 0.0045 * long * lens)
            image = Kernels.general("oldLens", extent, reach: 0.02 * long, [image.clampedToExtent(), soft, CIVector(cgRect: extent), lens])
        }
        let bloom = strong(.bloom)
        if bloom > 0 {
            let light = Kernels.color("bright", extent, [image]).clampedToExtent()
                .applyingGaussianBlur(sigma: 0.015 * max(extent.width, extent.height)).cropped(to: extent)
            image = Kernels.color("glow", extent, [image, light, bloom])
        }
        let halation = strong(.halation)
        if halation > 0 {
            let light = Kernels.color("bright", extent, [image]).clampedToExtent()
                .applyingGaussianBlur(sigma: 0.006 * max(extent.width, extent.height)).cropped(to: extent)
            image = Kernels.color("halo", extent, [image, light, halation])
        }
        let look = CIVector(x: r[.vignette] / 100, y: strong(.grain), z: r[.fade] / 100)
        let aged = CIVector(x: r[.lightLeak] / 100, y: r[.dust] / 100)
        if aged.x > 0 || aged.y > 0 {
            image = Kernels.color("aged", extent, [image, aged, CIVector(x: extent.width, y: extent.height), CGFloat(frame * 37 % 499)])
        }
        guard look.x != 0 || look.y != 0 || look.z != 0 else { return image }
        return Kernels.color("finish", extent, [image, look, CIVector(x: extent.width, y: extent.height, z: CGFloat(frame * 71 % 997), w: CGFloat(frame * 131 % 991)), CIVector(x: 2.5 * scale * (1 + 0.025 * r[.grainSize]), y: r[.grainColor] / 100)])
    }
}
