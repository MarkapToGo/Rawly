import Foundation

/// Parts of a recipe that can be copied, pasted and stored in a preset.
public enum RecipeSection: String, Codable, CaseIterable, Sendable, Identifiable {
    case light, color, curves, mixer, grading, detail, effects, masks, retouch, crop
    public var id: String { rawValue }
    var group: Adjustment.Group? { Adjustment.Group(rawValue: rawValue) }
    /// Crop, masks and retouching belong to one photo, so they are left out unless asked for.
    public static let look = Set(allCases).subtracting([.crop, .masks, .retouch])
}

extension Recipe {
    /// Replaces whole sections with those of another recipe.
    public mutating func paste(_ other: Recipe, sections: Set<RecipeSection>) {
        for section in sections {
            if let group = section.group {
                for adjustment in group.adjustments { self[adjustment] = other[adjustment] }
                if section == .detail, other.cleaning > 0 { cleaning = other.cleaning }
                continue
            }
            switch section {
            case .curves: curves = other.curves
            case .mixer: mixer = other.mixer
            case .grading: grading = other.grading
            case .crop: geometry = other.geometry
            case .masks: masks = other.masks
            case .retouch: retouch = other.retouch
            default: break
            }
        }
        // With only some sections the preset is no longer complete.
        look = sections.isSuperset(of: RecipeSection.look) ? other.look : nil
    }

    /// All settings at a fraction of their strength. The crop stays out.
    public func scaled(_ s: Double) -> Recipe {
        var result = Recipe()
        for adjustment in Adjustment.allCases { result[adjustment] = self[adjustment] * s }
        result.curves = curves.scaled(s)
        result.mixer = mixer.scaled(s)
        result.grading = grading.scaled(s)
        return result
    }
}

public struct Preset: Identifiable, Hashable, Sendable {
    public enum Group: String, CaseIterable, Sendable, Identifiable {
        case cinematic, travel, vintage, occasion, night, film, clean, mono
        public var id: String { rawValue }
    }

    public var id: String
    public var name: String
    /// `nil` for my own presets.
    public var group: Group?
    public var recipe: Recipe
    /// Sections the preset replaces completely. Built-in presets also set the single sliders they use and leave the others alone.
    public var sections: Set<RecipeSection>

    public init(id: String = UUID().uuidString, name: String, group: Group? = nil, recipe: Recipe, sections: Set<RecipeSection>) {
        self.id = id; self.name = name; self.group = group; self.recipe = recipe; self.sections = sections
    }

    /// `strength` 0...1. Always start from the photo as it was before the preset.
    public func apply(to base: Recipe, strength: Double = 1) -> Recipe {
        var result = base
        let look = recipe.scaled(strength)
        if strength > 0 { result.paste(look, sections: sections.subtracting([.crop, .masks, .retouch])) }
        for adjustment in Adjustment.allCases where recipe[adjustment] != 0 && !sections.contains(where: { $0.group == adjustment.group }) {
            // Corrections made before, such as exposure, stay and add up.
            result[adjustment] = base[adjustment] + look[adjustment]
        }
        return result
    }
}

// MARK: - Files

/// Presets as files with their own version, so old files keep opening.
public enum PresetCoder {
    public static let fileExtension = "rawlypreset"

    public static func encode(_ preset: Preset) throws -> Data {
        let recipe = try JSONSerialization.jsonObject(with: RecipeCoder.encode(preset.recipe))
        return try JSONSerialization.data(withJSONObject: ["preset": 1, "id": preset.id, "name": preset.name, "sections": preset.sections.map(\.rawValue).sorted(), "recipe": recipe], options: [.sortedKeys, .prettyPrinted])
    }

    public static func decode(_ data: Data) throws -> Preset {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let version = json["preset"] as? Int, let name = json["name"] as? String,
              let recipe = json["recipe"] as? [String: Any], let sections = json["sections"] as? [String] else { throw RecipeError.notARecipe }
        guard version <= 1 else { throw RecipeError.newerVersion(version) }
        return Preset(id: json["id"] as? String ?? UUID().uuidString, name: name, recipe: try RecipeCoder.decode(JSONSerialization.data(withJSONObject: recipe)),
                      sections: Set(sections.compactMap(RecipeSection.init)))
    }
}

/// My own presets, one file each, plus order and favorites.
public struct PresetStore: Sendable {
    private struct Index: Codable { var order: [String] = []; var favorites: Set<String> = [] }
    private let folder: URL
    private var index = Index()
    public private(set) var presets: [Preset] = []
    public var favorites: Set<String> { index.favorites }

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: folder.appending(path: "index.json")) { index = (try? JSONDecoder().decode(Index.self, from: data)) ?? Index() }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == PresetCoder.fileExtension }
        let position = Dictionary(index.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        presets = files.compactMap { try? PresetCoder.decode(Data(contentsOf: $0)) }
            .sorted { (position[$0.id] ?? .max, $0.name) < (position[$1.id] ?? .max, $1.name) }
    }

    /// Identifiers can come from imported files, so they never become part of a path unchecked.
    private func url(_ id: String) -> URL {
        let safe = id.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" }.map(String.init).joined()
        return folder.appending(path: safe.isEmpty ? "preset" : safe).appendingPathExtension(PresetCoder.fileExtension)
    }

    public mutating func save(_ preset: Preset) throws {
        try PresetCoder.encode(preset).write(to: url(preset.id), options: .atomic)
        if let i = presets.firstIndex(where: { $0.id == preset.id }) { presets[i] = preset } else { presets.append(preset) }
        try saveIndex()
    }

    /// An imported preset never replaces one that exists.
    public mutating func importPreset(_ data: Data) throws {
        var preset = try PresetCoder.decode(data)
        preset.id = UUID().uuidString
        try save(preset)
    }

    public mutating func remove(_ id: String) throws {
        try FileManager.default.removeItem(at: url(id))
        presets.removeAll { $0.id == id }
        index.favorites.remove(id)
        try saveIndex()
    }

    public mutating func move(_ id: String, by distance: Int) throws {
        guard let from = presets.firstIndex(where: { $0.id == id }) else { return }
        let preset = presets.remove(at: from)
        presets.insert(preset, at: min(max(from + distance, 0), presets.count))
        try saveIndex()
    }

    public mutating func toggleFavorite(_ id: String) throws {
        if index.favorites.remove(id) == nil { index.favorites.insert(id) }
        try saveIndex()
    }

    private mutating func saveIndex() throws {
        index.order = presets.map(\.id)
        try JSONEncoder().encode(index).write(to: folder.appending(path: "index.json"), options: .atomic)
    }
}
