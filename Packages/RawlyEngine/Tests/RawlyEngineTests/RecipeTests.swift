import CoreGraphics
import Foundation
import Testing
@testable import RawlyEngine

@Suite struct RecipeTests {
    @Test func roundTripKeepsEverything() throws {
        var recipe = Recipe()
        recipe[.exposure] = 1.25
        recipe[.shadows] = -40
        recipe.geometry.straighten = 3
        recipe.geometry.crop = CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.5)
        recipe.raw.decoderVersion = "9.dng"
        #expect(try RecipeCoder.decode(RecipeCoder.encode(recipe)) == recipe)
    }

    /// This text is what version 1 wrote. It must open forever.
    @Test func opensStoredVersion1() throws {
        let json = #"{"version":1,"values":{"exposure":0.5,"futureSlider":7},"geometry":{"quarterTurns":1,"isFlipped":false,"straighten":2,"perspectiveVertical":0,"perspectiveHorizontal":0,"crop":[[0,0],[1,0.5]]}}"#
        let recipe = try RecipeCoder.decode(Data(json.utf8))
        #expect(recipe[.exposure] == 0.5)
        #expect(recipe.geometry.quarterTurns == 1 && recipe.geometry.crop.height == 0.5)
        #expect(String(decoding: try RecipeCoder.encode(recipe), as: UTF8.self).contains("futureSlider"))
        #expect(recipe.curves.isIdentity && recipe.mixer.isIdentity && recipe.grading == Grading())
    }

    @Test func migrationsRunInOrder() throws {
        let steps: [Int: RecipeCoder.Migration] = [
            1: { json in
                var values = json["values"] as! [String: Double]
                values["light"] = values.removeValue(forKey: "old")
                json["values"] = values
            },
            2: { json in
                var values = json["values"] as! [String: Double]
                values["light"]! *= 2
                json["values"] = values
            },
        ]
        let data = try RecipeCoder.migrate(Data(#"{"version":1,"values":{"old":4}}"#.utf8), to: 3, using: steps)
        let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(json["version"] as? Int == 3)
        #expect((json["values"] as? [String: Double])?["light"] == 8)
    }

    @Test func everyOldVersionHasAMigration() {
        for version in 1..<Recipe.currentVersion { #expect(RecipeCoder.migrations[version] != nil) }
    }

    @Test func rejectsForeignAndNewerData() {
        #expect(throws: RecipeError.newerVersion(99)) { try RecipeCoder.decode(Data(#"{"version":99}"#.utf8)) }
        #expect(throws: RecipeError.notARecipe) { try RecipeCoder.decode(Data("photo".utf8)) }
    }

    @Test func valuesAreClampedAndDefaultsAreNotStored() {
        var recipe = Recipe()
        recipe[.exposure] = 50
        #expect(recipe[.exposure] == 5)
        recipe[.contrast] = .nan
        recipe[.exposure] = 0
        #expect(recipe.isIdentity)
    }

    @Test func dragIsOneUndoStep() {
        var history = History(0)
        for i in 1...10 { history.update(i) }
        history.commit()
        history.set(20)
        history.undo()
        #expect(history.current == 10)
        history.undo()
        #expect(history.current == 0 && !history.canUndo)
        history.redo()
        #expect(history.current == 10 && history.canRedo)
        history.set(5)
        #expect(!history.canRedo)
    }

    @Test func draftsSurviveAndCanBeRemoved() throws {
        let store = try DraftStore(folder: Samples.temporaryFolder())
        var recipe = Recipe()
        recipe[.clarity] = 30
        try store.save(recipe, for: "a/b:c")
        #expect(try DraftStore(folder: store.folder).load("a/b:c") == recipe)
        try store.remove("a/b:c")
        #expect(try store.load("a/b:c") == nil)
    }
}
