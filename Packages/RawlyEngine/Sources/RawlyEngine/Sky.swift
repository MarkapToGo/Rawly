import CoreImage
import Foundation

/// Another sky. The ones that come with the app are computed, so they are sharp in every size and need no license.
public struct Sky: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case clouds, golden, sunset, storm, stars, photo
        /// How much of its light the land needs to look right. A sunny street below stars looks cut out.
        public var usualLight: Double { switch self { case .stars: 85; case .sunset: 65; default: 50 } }
    }

    public var kind = Kind.clouds
    /// Where the old sky is.
    public var area: MaskShape
    /// Lowest point of the sky, 0 is the bottom of the photo.
    var horizon: Double
    /// Name in `PictureStore`, for `photo`.
    public var picture: String?
    /// All 0...100.
    public var strength = 100.0
    /// How much the land takes on the light of the new sky.
    public var light = 50.0
    public var clouds = 50.0
    /// Moves the clouds, -100...100.
    public var position = 0.0
    public var isFlipped = false

    /// Takes the light along, unless I have set it myself.
    public mutating func choose(_ new: Kind) {
        if light == kind.usualLight { light = new.usualLight }
        kind = new
    }

    public init(area: MaskShape, in base: BaseImage, engine: RenderEngine) {
        self.area = area
        horizon = min(DepthBlur.place(of: area, in: base, engine: engine).ground, 0.9)
    }

    /// Linear Display P3.
    private struct Palette { var zenith: SIMD3<Double>, horizon: SIMD3<Double>, lit: SIMD3<Double>, shade: SIMD3<Double>, light: SIMD3<Double>, sun: SIMD3<Double>, cover: Double, stars = 0.0 }

    private var palette: Palette {
        switch kind {
        case .clouds, .photo: Palette(zenith: [0.055, 0.17, 0.46], horizon: [0.42, 0.62, 0.85], lit: [0.97, 0.97, 0.98], shade: [0.46, 0.54, 0.66], light: [1.02, 1.0, 0.96], sun: [0.1, 0.1, 0.08], cover: 0)
        case .golden: Palette(zenith: [0.13, 0.25, 0.46], horizon: [0.98, 0.66, 0.34], lit: [1.0, 0.8, 0.52], shade: [0.42, 0.33, 0.36], light: [1.1, 0.95, 0.74], sun: [0.8, 0.5, 0.2], cover: -0.02)
        case .sunset: Palette(zenith: [0.05, 0.07, 0.2], horizon: [0.95, 0.3, 0.1], lit: [0.98, 0.36, 0.2], shade: [0.13, 0.08, 0.16], light: [0.9, 0.66, 0.56], sun: [0.9, 0.38, 0.1], cover: 0.02)
        case .storm: Palette(zenith: [0.06, 0.075, 0.1], horizon: [0.4, 0.43, 0.46], lit: [0.42, 0.45, 0.49], shade: [0.045, 0.055, 0.075], light: [0.68, 0.72, 0.78], sun: [0, 0, 0], cover: 0.22)
        case .stars: Palette(zenith: [0.004, 0.008, 0.025], horizon: [0.03, 0.05, 0.11], lit: [0.05, 0.065, 0.1], shade: [0.008, 0.012, 0.025], light: [0.2, 0.26, 0.42], sun: [0, 0, 0], cover: -0.16, stars: 1)
        }
    }

    func apply(to image: CIImage, base: BaseImage) -> CIImage {
        guard strength > 0 else { return image }
        let extent = image.extent, matte = MaskRenderer.stored(Mask(id: "sky", parts: [MaskPart(shape: area)]), base), p = palette
        func vector(_ c: SIMD3<Double>) -> CIVector { CIVector(x: c.x, y: c.y, z: c.z) }
        let ground = extent.minY + horizon * extent.height
        var sky: CIImage, tint = p.light
        if kind == .photo {
            guard let picture, let photo = PictureStore.shared.image(picture) else { return image }
            // Fills the sky; its lower end lies on the horizon.
            let height = extent.maxY - ground, scale = max(extent.width / photo.extent.width, height / photo.extent.height)
            let size = CGSize(width: photo.extent.width * scale, height: photo.extent.height * scale)
            var place = CGAffineTransform(scaleX: isFlipped ? -scale : scale, y: scale)
            place = place.concatenating(.init(translationX: extent.midX + (isFlipped ? 1 : -1) * size.width / 2 + position / 200 * (size.width - extent.width), y: ground - (size.height - height) * (0.5 - position / 200)))
            sky = photo.transformed(by: place, highQualityDownsample: true).clampedToExtent().cropped(to: extent)
            let c = Self.average(picture, photo), light = max((c * WhiteBalance.luma).sum(), 0.01)
            tint = SIMD3(pow(c.x / light, 0.6), pow(c.y / light, 0.6), pow(c.z / light, 0.6)) * min(max(pow(light / 0.4, 0.4), 0.45), 1.08)
        } else {
            sky = Kernels.color("sky", extent, [CIVector(x: extent.midX, y: ground, z: extent.width, w: max(extent.maxY - ground, extent.height * 0.2)), vector(p.zenith), vector(p.horizon), vector(p.lit), vector(p.shade), vector(p.sun),
                                                CIVector(x: p.cover + (clouds - 50) / 100 * 0.55, y: p.stars, z: isFlipped ? -1 : 1, w: position / 100)])
        }
        let old = Kernels.color("onlySky", extent, [image, matte]).clampedToExtent().applyingGaussianBlur(sigma: max(extent.width, extent.height) * 0.0035).cropped(to: extent)
        return Kernels.color("newSky", extent, [image, sky, matte, old, vector(tint), CIVector(x: strength / 100, y: light / 100)])
    }

    private static let averages = TableCache<String>()

    private static func average(_ id: String, _ photo: CIImage) -> SIMD3<Double> {
        let one = averages.image(for: id) { photo.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: photo.extent)]) }
        let p = RenderEngine.shared.pixel(one, at: .zero)
        return SIMD3(Double(p.x), Double(p.y), Double(p.z))
    }
}
