import CoreImage
import Foundation
@testable import RawlyEngine
import Testing

@Suite struct CleanerTests {
    /// A gray photo with a pattern that stands for noise, and its clean copy.
    static var base: BaseImage {
        var base = Samples.base(width: 100, height: 80) { u, v in SIMD3(repeating: 0.4 + ((Int(u * 100) + Int(v * 80)) % 2 == 0 ? 0.05 : -0.05)) }
        base.clean = Samples.base(width: 100, height: 80) { _, _ in SIMD3(repeating: 0.4) }.image
        return base
    }

    static func spread(_ image: CIImage) -> Float { let v = Samples.pixels(image).map(\.y); return v.max()! - v.min()! }

    @Test func mixesTheCleanCopy() {
        var recipe = Recipe()
        #expect(Self.spread(Pipeline.render(Self.base, recipe)) > 0.09)
        recipe.cleaning = 50
        #expect(abs(Self.spread(Pipeline.render(Self.base, recipe)) - 0.05) < 0.01)
        recipe.cleaning = 100
        #expect(Self.spread(Pipeline.render(Self.base, recipe)) < 0.004)
    }

    /// Without the copy the filter has to do it.
    @Test func worksWithoutTheCopy() {
        var base = Self.base, recipe = Recipe()
        base.clean = nil
        recipe.cleaning = 100
        #expect(Self.spread(Pipeline.render(base, recipe)) < 0.07)
    }

    @Test func sameNameForTheSamePhoto() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, base) in [("a", Self.base), ("c", Samples.base(width: 90, height: 80))] {
            try Samples.engine.context.writePNGRepresentation(of: base.image, to: folder.appending(path: name + ".png"), format: .RGBA16, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        }
        try FileManager.default.copyItem(at: folder.appending(path: "a.png"), to: folder.appending(path: "b.png"))
        let names = try ["a", "b", "c"].map { Cleaner.file(for: try PhotoSource(url: folder.appending(path: $0 + ".png")), options: RawOptions()) }
        #expect(names[0] == names[1] && names[0] != names[2])
    }

    @Test func isStored() throws {
        var recipe = Recipe()
        recipe.cleaning = 70
        #expect(!recipe.isIdentity)
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    /// With the real model, from file to file.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RAWLY_GALLERY"] != nil)) func cleansAPhoto() async throws {
        let engine = Samples.engine, folder = URL(filePath: ProcessInfo.processInfo.environment["RAWLY_GALLERY"]!), source = try PhotoSource(url: folder.appending(path: "photos/IMG_0002.JPG"))
        let start = ContinuousClock.now
        if let file = Cleaner.file(for: source, options: RawOptions()) { try? FileManager.default.removeItem(at: file) }
        try await Cleaner.prepare(source, options: RawOptions(), engine: engine)
        print("CLEANED", source.fullSize, ContinuousClock.now - start)
        #expect(Cleaner.isReady(source, options: RawOptions()))
        let base = try engine.decode(source, options: RawOptions(), longEdge: 800), clean = try #require(base.clean)
        let a = Samples.pixels(base.image), b = Samples.pixels(clean)
        #expect(zip(a, b).reduce(Float(0)) { $0 + abs($1.0.y - $1.1.y) } / Float(a.count) < 0.01)
    }
}
