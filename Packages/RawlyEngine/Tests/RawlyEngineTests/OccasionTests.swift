import CoreImage
@testable import RawlyEngine
import Testing
import Vision

@Suite struct OccasionTests {
    @Test(arguments: Occasion.allCases) func everyOccasionHasItsLooks(_ occasion: Occasion) {
        for scene in AutoAdjust.Scene.allCases {
            let looks = AutoAdjust.looks(for: scene, occasion: occasion)
            #expect(looks.count == 8 && Set(looks.map(\.id)).count == 8, "\(scene)")
            #expect(looks.first?.id == occasion.looks[0])
        }
        // A label the system does not know would never be found.
        let known = Set(ClassifyImageRequest().supportedIdentifiers)
        #expect(occasion.labels.allSatisfy(known.contains), "\(occasion.labels)")
    }

    @Test func choosesTheClearestOne() {
        #expect(Occasion.find(["beach": 0.9, "dog": 0.5], scene: .landscape) == .beach)
        #expect(Occasion.find(["wedding": 0.8, "beach": 0.85], scene: .portrait) == .wedding, "Special before common")
        #expect(Occasion.find(["sunset_sunrise": 0.9], scene: .portrait) == nil)
        #expect(Occasion.find(["beach": 0.9], scene: .night) == nil)
        #expect(Occasion.find(["dog": 0.2], scene: .general) == nil)
    }

    /// Below a blue sky the looks that turn it gray come last or make room, but something bold stays.
    @Test func looksSuitTheSky() throws {
        let extent = CGRect(x: 0, y: 0, width: 300, height: 200), space = Pipeline.workingSpace
        let wall = CIImage(color: CIColor(red: 0.45, green: 0.36, blue: 0.25, colorSpace: space)!).cropped(to: extent)
        let sky = CIImage(color: CIColor(red: 0.2, green: 0.38, blue: 0.75, colorSpace: space)!).cropped(to: CGRect(x: 0, y: 80, width: 300, height: 120))
        let base = BaseImage(image: sky.composited(over: wall), scale: 1, fullSize: extent.size, headroom: 1), engine = Samples.engine
        let analysis = AutoAdjust.Analysis(scene: .city, statistics: .init(), face: nil, isDark: false, isBright: false, isEvening: false)
        let usual = AutoAdjust.looks(for: .city), found = AutoAdjust.looks(for: analysis, corrected: Recipe(), base: base, engine: engine)
        #expect(found.count == 8 && Set(found.map(\.id)).count == 8)
        #expect(found.last == usual.last && found != usual)
        #expect(found.filter { !usual.contains($0) }.count <= 3)
        let evening = AutoAdjust.Analysis(scene: .city, statistics: .init(), face: nil, isDark: false, isBright: false, isEvening: true)
        #expect(AutoAdjust.looks(for: evening, corrected: Recipe(), base: base, engine: engine) == usual)
    }
}
