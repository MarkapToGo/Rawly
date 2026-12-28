import CoreGraphics
@testable import RawlyEngine
import Testing

@Suite struct AlignmentTests {
    @Test func shiftReachesBothBorders() {
        var g = Geometry()
        #expect(!g.canShiftX && g.cropShiftX == 0)
        g.cropSize = 50
        #expect(g.crop == CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        g.cropShiftX = -100; g.cropShiftY = 100
        #expect(g.crop.minX == 0 && g.crop.maxY == 1)
        #expect(g.cropShiftX == -100 && g.cropShiftY == 100)
        // Growing at the border stays inside the photo.
        g.cropSize = 80
        #expect(g.crop.minX >= 0 && g.crop.maxY <= 1.0001 && abs(g.crop.width - 0.8) < 1e-9)
    }

    @Test(arguments: [0.02, 0.3, 0.5, 0.9]) func centersASubject(x: Double) {
        var g = Geometry()
        g.crop = CGRect(x: 0, y: 0.2, width: 1, height: 0.6)
        g.center(on: CGPoint(x: x, y: 0.45))
        #expect(g.crop.minX >= 0 && g.crop.maxX <= 1.0001 && g.crop.minY >= 0 && g.crop.maxY <= 1.0001)
        #expect(abs(g.crop.width / g.crop.height - 1 / 0.6) < 1e-6)
        if x >= 0.3, x <= 0.7 { #expect(abs(g.crop.midX - x) < 1e-6 && abs(g.crop.midY - 0.45) < 1e-6) }
        #expect(g.crop.width >= 0.599)
        // Once more changes nothing.
        let first = g.crop
        g.center(on: CGPoint(x: x, y: 0.45))
        #expect(abs(g.crop.width - first.width) < 1e-6 && abs(g.crop.minX - first.minX) < 1e-6 && abs(g.crop.minY - first.minY) < 1e-6)
    }

    @Test func aNarrowCropStaysUsable() {
        var g = Geometry()
        g.crop = CGRect(x: 0, y: 0.3, width: 1, height: 0.25)
        g.cropSize = 5
        #expect(g.crop.height >= 0.0499 && abs(g.crop.width / g.crop.height - 4) < 1e-6)
        g.center(on: CGPoint(x: 0.01, y: 0.01))
        #expect(g.crop.height >= 0.0499)
    }
}
