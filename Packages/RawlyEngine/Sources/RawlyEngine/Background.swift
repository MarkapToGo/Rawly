import CoreImage

/// Takes the background away or puts something else behind the subject.
public struct Background: Codable, Hashable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable { case transparent, color, blur, depth }

    public var style = Style.transparent
    /// What stays.
    public var subject: MaskShape
    /// sRGB, 0...1.
    public var red = 1.0, green = 1.0, blue = 1.0
    /// 0...100
    public var blur = 50.0
    /// Softness of the border, 0...100.
    public var edge = 4.0

    /// For `depth`: distance of the subject on the scale of the depth map, and the height of the place where it stands.
    var focus: Double?
    var ground: Double?

    public init(subject: MaskShape) { self.subject = subject }

    /// Also finds out where the subject stands.
    public init(subject: MaskShape, in base: BaseImage, engine: RenderEngine) {
        self.subject = subject
        let place = DepthBlur.place(of: subject, in: base, engine: engine)
        focus = place.focus
        ground = place.ground
    }

    /// `image` is the finished photo, already cropped.
    func apply(to image: CIImage, base: BaseImage, geometry: Geometry, showsFullFrame: Bool) -> CIImage {
        var part = MaskPart(shape: subject)
        part.feather = edge
        var matte = MaskRenderer.stored(Mask(id: "background", parts: [part]), base)
        if !geometry.isIdentity { matte = GeometryPlan(geometry, source: base.image.extent.size).apply(to: matte, cropped: !showsFullFrame) }
        let extent = image.extent, behind: CIImage
        switch style {
        case .transparent:
            behind = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
        case .color:
            behind = CIImage(color: CIColor(red: red, green: green, blue: blue, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? .white).cropped(to: extent)
        case .depth:
            var amount = DepthBlur.amount(self, base)
            if !geometry.isIdentity { amount = GeometryPlan(geometry, source: base.image.extent.size).apply(to: amount, cropped: !showsFullFrame) }
            behind = DepthBlur.blurred(Kernels.color("withoutSubject", extent, [image, matte]), amount: amount, over: image, radius: (0.002 + blur / 100 * 0.03) * max(extent.width, extent.height))
        case .blur:
            // Without the subject, otherwise it would glow around itself.
            let sigma = (0.002 + blur / 100 * 0.03) * max(extent.width, extent.height)
            let around = Kernels.color("withoutSubject", extent, [image, matte]).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
            behind = Kernels.color("filled", extent, [around, image])
        }
        return Kernels.color("cutOut", extent, [image, matte, behind])
    }
}
