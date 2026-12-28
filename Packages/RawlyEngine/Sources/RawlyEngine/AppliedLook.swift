import Foundation

/// A preset in a recipe. Settings I changed myself afterwards always stay.
public struct AppliedLook: Codable, Hashable, Sendable {
    /// Everything a preset can change.
    struct Settings: Codable, Hashable, Sendable {
        var values: [String: Double]
        var curves: Curves
        var mixer: ColorMixer
        var grading: Grading

        init(_ r: Recipe) { values = r.values; curves = r.curves; mixer = r.mixer; grading = r.grading }

        var recipe: Recipe {
            var r = Recipe()
            for adjustment in Adjustment.allCases { r[adjustment] = values[adjustment.rawValue] ?? 0 }
            r.curves = curves; r.mixer = mixer; r.grading = grading
            return r
        }
    }

    public let id: String
    public internal(set) var strength: Double
    /// The photo without the preset, the start of the preset (after Auto for Auto Looks), and the result.
    let before: Settings
    let start: Settings
    var after: Settings
    let preset: Settings
    let sections: [String]

    func result(_ strength: Double) -> Recipe {
        Preset(id: id, name: "", recipe: preset.recipe, sections: Set(sections.compactMap(RecipeSection.init))).apply(to: start.recipe, strength: strength)
    }
}

extension Recipe {
    /// Moves everything that still has the value of `old` to `new`.
    private mutating func replace(_ old: Recipe, with new: Recipe) {
        for adjustment in Adjustment.allCases where self[adjustment] == old[adjustment] { self[adjustment] = new[adjustment] }
        if curves == old.curves { curves = new.curves }
        if mixer == old.mixer { mixer = new.mixer }
        if grading == old.grading { grading = new.grading }
    }

    public var withoutLook: Recipe {
        guard let look else { return self }
        var result = self
        result.replace(look.after.recipe, with: look.before.recipe)
        result.look = nil
        return result
    }

    /// Replaces the preset in use. `corrected` holds light and color from Auto for Auto Looks.
    public mutating func apply(_ preset: Preset, id: String? = nil, corrected: Recipe? = nil, strength: Double = 1) {
        let before = withoutLook
        var start = before
        if let corrected { start.paste(corrected, sections: [.light, .color]) }
        self = preset.apply(to: start, strength: strength)
        look = AppliedLook(id: id ?? preset.id, strength: strength, before: .init(before), start: .init(start), after: .init(self), preset: .init(preset.recipe), sections: preset.sections.map(\.rawValue).sorted())
    }

    public mutating func setLookStrength(_ strength: Double) {
        guard var current = look else { return }
        let next = current.result(strength)
        replace(current.after.recipe, with: next)
        current.strength = strength
        current.after = .init(next)
        look = current
    }
}
