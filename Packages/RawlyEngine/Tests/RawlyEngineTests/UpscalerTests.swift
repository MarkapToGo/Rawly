import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct UpscalerTests {
    @Test(arguments: [100, 960, 961, 1900, 2208, 4032]) func piecesCoverEverything(_ length: Int) {
        let starts = Upscaler.starts(length: length, piece: 960)
        #expect(starts.first == 0 && Set(starts).count == starts.count)
        if length > 960 { #expect(starts.last! + 960 == length) }
        for (a, b) in zip(starts, starts.dropFirst()) { #expect(a + 960 - b >= Upscaler.overlap) }
    }

    @Test func offersOnlyWhatFits() {
        #expect(Upscaler.factors(for: CGSize(width: 1000, height: 1000)) == [2, 4])
        #expect(Upscaler.factors(for: CGSize(width: 4032, height: 3024)) == [2])
        #expect(Upscaler.factors(for: CGSize(width: 8064, height: 6048)).isEmpty)
    }

    /// Needs Apple's model, so it only runs where that is wanted.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RAWLY_GALLERY"] != nil)) func exportsLarger() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appending(path: "a.png"), result = folder.appending(path: "b.png"), engine = Samples.engine
        try engine.context.writePNGRepresentation(of: BackgroundTests.base.image, to: photo, format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        var settings = ExportSettings()
        settings.format = .png
        try await engine.exportEnlarged(PhotoSource(url: photo), recipe: BackgroundTests.recipe(.transparent), settings: settings, factor: 2, to: result) { _ in }
        let image = try #require(CIImage(contentsOf: result)), corner = BackgroundTests.pixel(image, 20, 20), middle = BackgroundTests.pixel(image, 400, 300)
        #expect(image.extent.size == CGSize(width: 800, height: 600))
        #expect(corner.w < 0.02)
        #expect(abs(middle.x - 0.8) < 0.06 && middle.y < 0.16 && middle.w > 0.99, "\(middle)")
    }
}
