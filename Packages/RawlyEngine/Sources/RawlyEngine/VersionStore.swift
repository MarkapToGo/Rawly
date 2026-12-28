import CryptoKit
import Foundation

/// A named state of one photo.
public struct EditVersion: Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    public let date: Date
    public let recipe: Recipe

    public init(id: String = UUID().uuidString, name: String, date: Date = .now, recipe: Recipe) {
        self.id = id; self.name = name; self.date = date; self.recipe = recipe
    }
}

/// Named versions, one file per photo. They stay on this device, also when the photo is reverted.
public struct VersionStore: Sendable {
    public let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ photo: String) -> URL {
        folder.appending(path: SHA256.hash(data: Data(photo.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    /// The stored entries. Damaged files throw, so they are never overwritten by accident.
    private func entries(_ photo: String) throws -> [[String: Any]] {
        let file = url(photo)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        guard let entries = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]] else { throw RecipeError.notARecipe }
        return entries
    }

    private func write(_ entries: [[String: Any]], _ photo: String) throws {
        if entries.isEmpty {
            if FileManager.default.fileExists(atPath: url(photo).path) { try FileManager.default.removeItem(at: url(photo)) }
        } else {
            try JSONSerialization.data(withJSONObject: entries, options: .sortedKeys).write(to: url(photo), options: .atomic)
        }
    }

    /// Newest first. Entries from a newer version of the app are left out here but stay in the file.
    public func versions(of photo: String) throws -> [EditVersion] {
        try entries(photo).compactMap { entry in
            guard let id = entry["id"] as? String, let name = entry["name"] as? String, let date = entry["date"] as? Double, let json = entry["recipe"],
                  JSONSerialization.isValidJSONObject(json), let recipe = try? RecipeCoder.decode(JSONSerialization.data(withJSONObject: json)) else { return nil }
            return EditVersion(id: id, name: name, date: Date(timeIntervalSince1970: date), recipe: recipe)
        }.sorted { $0.date > $1.date }
    }

    public func add(_ version: EditVersion, to photo: String) throws {
        let recipe = try JSONSerialization.jsonObject(with: RecipeCoder.encode(version.recipe))
        try write(entries(photo) + [["id": version.id, "name": version.name, "date": version.date.timeIntervalSince1970, "recipe": recipe]], photo)
    }

    public func rename(_ id: String, to name: String, of photo: String) throws {
        try write(entries(photo).map { entry in
            guard entry["id"] as? String == id else { return entry }
            return entry.merging(["name": name]) { $1 }
        }, photo)
    }

    public func remove(_ id: String, of photo: String) throws {
        try write(entries(photo).filter { $0["id"] as? String != id }, photo)
    }
}
