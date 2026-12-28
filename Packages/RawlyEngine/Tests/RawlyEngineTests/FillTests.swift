import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

/// Rawly no longer removes objects itself. Photos that were edited with it before keep their look.
@Suite struct FillTests {
    @Test func storedFillsAreStillShown() throws {
        let engine = RenderEngine.shared, size = CGSize(width: 200, height: 100), rect = CGRect(origin: .zero, size: size)
        let base = BaseImage(image: CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: rect), scale: 1, fullSize: size, headroom: 1)
        let mask = Matte(width: 100, height: 100, pixels: [UInt8](repeating: 255, count: 100 * 100))
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let fill = try #require(Fill(region: CGRect(x: 0, y: 0, width: 0.5, height: 1), picture: blue, mask: mask, engine: engine))
        var stroke = BrushStroke(radius: 0.1, hardness: 1)
        stroke.add(CGPoint(x: 0.25, y: 0.5), pressure: 1)
        var spot = RetouchSpot(mode: .remove, stroke: stroke, offset: .zero)
        spot.fill = fill
        var recipe = Recipe()
        recipe.retouch = [spot]
        let stored = try RecipeCoder.decode(RecipeCoder.encode(recipe))
        let pixels = Samples.pixels(Pipeline.render(base, stored))
        #expect(pixels[50 * 200 + 50].z > pixels[50 * 200 + 50].x)
        #expect(pixels[50 * 200 + 150].x > pixels[50 * 200 + 150].z)
    }

    @Test func closesGapsBetweenLegs() {
        // Two legs, three pixels apart, and another person far away.
        var pixels = [UInt8](repeating: 0, count: 100 * 100)
        for row in 40..<60 { for column in [30, 31, 35, 36, 80, 81] { pixels[row * 100 + column] = 255 } }
        let closed = Matte(width: 100, height: 100, pixels: pixels).closed(0.02, below: 0.03)
        func at(_ x: Int, _ y: Int) -> Bool { closed.pixels[y * 100 + x] > 100 }
        #expect(at(33, 50) && !at(60, 50) && !at(28, 50) && !at(38, 50))
        #expect(at(30, 62) && !at(30, 63) && !at(30, 39))
    }
}
