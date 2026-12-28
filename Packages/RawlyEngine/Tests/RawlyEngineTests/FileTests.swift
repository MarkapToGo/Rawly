import CoreImage
import CryptoKit
import Foundation
import ImageIO
import simd
import Testing
@testable import RawlyEngine

@Suite struct FileTests {
    @Test(arguments: ExportSettings.Format.allCases) func exportsEveryFormat(_ format: ExportSettings.Format) throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try Samples.jpeg(in: folder)
        let hash = SHA256.hash(data: try Data(contentsOf: original))
        var recipe = Recipe()
        recipe[.exposure] = 0.3
        var settings = ExportSettings()
        settings.format = format
        settings.longEdge = 600
        let url = folder.appending(path: "out.\(format.rawValue)")
        try Samples.engine.export(PhotoSource(url: original), recipe: recipe, settings: settings, to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == format.type.identifier)
        let p = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as! [String: Any]
        #expect(p[kCGImagePropertyPixelWidth as String] as? Int == 600 && p[kCGImagePropertyPixelHeight as String] as? Int == 400)
        #expect((p[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
        #expect(p[kCGImagePropertyGPSDictionary as String] == nil, "Location must be removed by default")
        #expect(SHA256.hash(data: try Data(contentsOf: original)) == hash, "The original was changed")
    }

    @Test func metadataAndLocationFollowTheSettings() throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try PhotoSource(url: Samples.jpeg(in: folder))
        func properties(_ settings: ExportSettings) throws -> [String: Any] {
            let url = folder.appending(path: "\(UUID().uuidString).jpg")
            try Samples.engine.export(source, recipe: Recipe(), settings: settings, to: url)
            return CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil) as! [String: Any]
        }
        var settings = ExportSettings()
        settings.format = .jpeg
        settings.includesLocation = true
        let kept = try properties(settings)
        #expect(kept[kCGImagePropertyGPSDictionary as String] != nil)
        #expect((kept[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] as? String == "Test Camera")
        settings.includesMetadata = false
        settings.includesLocation = false
        let removed = try properties(settings)
        #expect((removed[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] == nil)
    }

    @Test func sidewaysPhotosAreUpright() throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try PhotoSource(url: Samples.jpeg(in: folder, orientation: 6))
        #expect(source.fullSize == CGSize(width: 800, height: 1200))
        #expect(try Samples.engine.decode(source, options: RawOptions(), longEdge: 300).image.extent.size == CGSize(width: 200, height: 300))
    }

    @Test func decodesRAW() async throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try PhotoSource(url: Samples.dng(in: folder))
        #expect(source.isRAW && source.fullSize == CGSize(width: 1024, height: 768))
        let ready = await source.prepareDecoder(pinned: nil, timeout: 20)
        print("RAW decoder: preferred \(source.preferredDecoder ?? "-"), ready \(ready ?? "-")")
        var options = RawOptions()
        options.decoderVersion = ready
        let base = try Samples.engine.decode(source, options: options)
        // The red patch must be red, and in the right place.
        let red = Samples.engine.pixel(base.image, at: CGPoint(x: 80, y: 768 * 0.48))
        #expect(red.x > red.y * 2 && red.x > red.z * 2)
        let small = try Samples.engine.decode(source, options: options, longEdge: 512)
        #expect(small.image.extent.width == 512)
        let same = Samples.engine.pixel(small.image, at: CGPoint(x: 40, y: 384 * 0.48))
        #expect(abs(red - same).max() < 0.03)
    }

    /// RAW photos are HDR, so this also covers the conversion to SDR.
    @Test func rawHasAHistogramAndExports() async throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try PhotoSource(url: Samples.dng(in: folder))
        var recipe = Recipe()
        recipe.raw.decoderVersion = await source.prepareDecoder(pinned: nil, timeout: 20)
        recipe[.shadows] = 30
        let base = try Samples.engine.decode(source, options: recipe.raw)
        let image = Pipeline.render(base, recipe)
        let pixels = Samples.pixels(image)
        #expect(pixels.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        let bins = Samples.engine.histogram(image)
        let filled = bins.filter { $0.max() > 0 }.count
        print("RAW histogram: \(filled) bins, headroom \(base.headroom), range \(pixels.map(\.y).min()!)...\(pixels.map(\.y).max()!)")
        #expect(filled > 60)
        var settings = ExportSettings.fullQuality
        settings.longEdge = 512
        let url = folder.appending(path: "hdr.heic")
        try Samples.engine.export(source, recipe: recipe, settings: settings, to: url)
        let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let gainMap = CGImageSourceCopyAuxiliaryDataInfoAtIndex(file, 0, kCGImageAuxiliaryDataTypeHDRGainMap) ?? CGImageSourceCopyAuxiliaryDataInfoAtIndex(file, 0, kCGImageAuxiliaryDataTypeISOGainMap)
        #expect((gainMap != nil) == (base.headroom > 1.01))
    }

    @Test func rejectsFilesThatAreNotPhotos() throws {
        let folder = try Samples.temporaryFolder()
        let url = folder.appending(path: "text.jpg")
        try Data("hello".utf8).write(to: url)
        #expect(throws: PhotoError.self) { try PhotoSource(url: url) }
    }
}
