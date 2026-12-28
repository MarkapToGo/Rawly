import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct UprightTests {
    /// A facade with windows, leaning by the wanted amounts. The same formula as `GeometryPlan`, backwards.
    static func facade(vertical: Double, tilt: Double) -> BaseImage {
        Samples.base(width: 900, height: 700) { u, v in
            let x = (u * 900 - 450) / 450, y = (350 - v * 700) / 450, p = vertical / 100 * 0.35, z = 1 + p * y, angle = -tilt * .pi / 180
            let a = x / z, b = y / z, across = a * cos(angle) - b * sin(angle), up = a * sin(angle) + b * cos(angle)
            let column = across * 7, row = up * 6
            let isWindow = abs(column - column.rounded()) < 0.28 && abs(row - row.rounded()) < 0.33
            return abs(across) > 0.93 ? SIMD3(0.35, 0.5, 0.75) : isWindow ? SIMD3(0.06, 0.07, 0.09) : SIMD3(0.55, 0.45, 0.33)
        }
    }

    @Test(arguments: [(30.0, 0.0), (55, 2), (-25, -1.5), (0, 3), (70, -3)]) func findsLeaningWalls(vertical: Double, tilt: Double) throws {
        let found = try #require(UprightDetector.find(Self.facade(vertical: vertical, tilt: tilt), geometry: Geometry(), engine: .shared))
        #expect(abs(found.vertical - vertical) < 6 && abs(found.straighten - tilt) < 0.7, "\(found)")
    }

    @Test func leavesOthersAlone() {
        // An upright facade and hills without walls.
        #expect(UprightDetector.find(Self.facade(vertical: 0, tilt: 0), geometry: Geometry(), engine: .shared) == nil)
        #expect(UprightDetector.find(Samples.base(width: 900, height: 600) { u, v in Samples.scene(u, v) }, geometry: Geometry(), engine: .shared) == nil)
    }
}
