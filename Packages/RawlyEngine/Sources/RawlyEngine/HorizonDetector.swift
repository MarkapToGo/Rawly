import CoreImage
import Vision

public enum HorizonDetector {
    /// The `straighten` value that levels the photo, or `nil` without a clear horizon.
    public static func straightenAngle(_ base: BaseImage, geometry: Geometry, engine: RenderEngine) async -> Double? {
        var upright = Geometry()
        upright.quarterTurns = geometry.quarterTurns
        upright.isFlipped = geometry.isFlipped
        var recipe = Recipe()
        recipe.geometry = upright
        let image = Pipeline.render(base, recipe)
        let factor = min(1024 / max(image.extent.width, image.extent.height), 1)
        let small = image.transformed(by: .init(scaleX: factor, y: factor))
        guard let cg = engine.context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
              let result = try? await DetectHorizonRequest().perform(on: cg) else { return nil }
        let degrees = result.angle.converted(to: .degrees).value
        guard degrees.isFinite, abs(degrees) <= 45 else { return nil }
        // Vision reports how far the horizon is tilted clockwise, so the correction turns the other way.
        return -(degrees * 10).rounded() / 10
    }
}
