import Foundation
import Testing
@testable import RawlyEngine

@Suite struct HistoryTests {
    @Test func jumpsToAnyStepAndBack() {
        var history = History(0)
        for i in 1...4 { history.set(i, label: "\(i)") }
        history.jump(to: 1)
        #expect(history.current == 1 && history.index == 1 && history.steps.map(\.value) == [0, 1, 2, 3, 4])
        history.jump(to: 4)
        #expect(history.current == 4 && history.steps.last?.label == "4" && !history.canRedo)
        history.jump(to: 9)
        #expect(history.current == 4)
        history.jump(to: 2)
        history.set(9)
        #expect(history.steps.map(\.value) == [0, 1, 2, 9] && history.steps[3].label == nil)
    }

    @Test func aDragWithoutChangeKeepsTheLabel() {
        var history = History(0)
        history.set(1, label: "auto")
        history.update(5); history.update(1); history.commit()
        #expect(history.steps.count == 2 && history.steps[1].label == "auto")
    }

    @Test func namesTheSteps() {
        var recipe = Recipe()
        func step(_ edit: (inout Recipe) -> Void) -> EditStep { let old = recipe; edit(&recipe); return .between(old, recipe) }
        #expect(step { $0[.exposure] = 1 } == .adjustment(.exposure))
        #expect(step { $0.curves[.master] = [CurvePoint(0, 0.1), CurvePoint(1, 1)] } == .curves)
        #expect(step { $0.geometry.rotateClockwise() } == .crop)
        #expect(step { $0.apply(Samples.preset("film.golden-roll")) } == .preset(Samples.preset("film.golden-roll").id))
        #expect(step { $0.setLookStrength(0.5) } == .presetStrength(0.5))
        #expect(step { $0 = $0.withoutLook } == .presetRemoved)
        #expect(step { $0[.exposure] = 2; $0[.contrast] = 5 } == .several)
        #expect(step { $0 = Recipe() } == .reset)
    }

    @Test func versionsAreStoredPerPhoto() throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try VersionStore(folder: folder)
        var recipe = Recipe()
        recipe[.contrast] = 12
        recipe.apply(Samples.preset("film.warm-print"))
        let a = EditVersion(name: "A", date: Date(timeIntervalSince1970: 1), recipe: recipe), b = EditVersion(name: "B", date: Date(timeIntervalSince1970: 2), recipe: Recipe())
        try store.add(a, to: "x"); try store.add(b, to: "x")
        #expect(try store.versions(of: "x") == [b, a])
        #expect(try store.versions(of: "y").isEmpty)
        try store.rename(a.id, to: "Warm", of: "x")
        try store.remove(b.id, of: "x")
        #expect(try VersionStore(folder: folder).versions(of: "x").map(\.name) == ["Warm"])
        try store.remove(a.id, of: "x")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func unreadableVersionsAreNeverLost() throws {
        let folder = try Samples.temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try VersionStore(folder: folder)
        try store.add(EditVersion(name: "A", recipe: Recipe()), to: "x")
        let file = try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        // One entry from a future app version.
        let text = try String(contentsOf: file, encoding: .utf8)
        try (text.dropLast() + #",{"id":"n","name":"New","date":5,"recipe":{"version":999,"values":{}}}]"#).write(to: file, atomically: true, encoding: .utf8)
        #expect(try store.versions(of: "x").map(\.name) == ["A"])
        try store.add(EditVersion(name: "B", recipe: Recipe()), to: "x")
        #expect(try String(contentsOf: file, encoding: .utf8).contains("999"))
        // A damaged file is reported and not replaced.
        try "broken".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try store.add(EditVersion(name: "C", recipe: Recipe()), to: "x") }
        #expect(try String(contentsOf: file, encoding: .utf8) == "broken")
    }
}
