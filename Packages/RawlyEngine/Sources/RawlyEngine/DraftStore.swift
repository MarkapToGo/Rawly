import CryptoKit
import Foundation

/// Recipes kept on this device: unsaved work on library photos, and all edits of files opened from Files or Finder.
public struct DraftStore: Sendable {
    public let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func url(_ id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    public func save(_ recipe: Recipe, for id: String) throws {
        try RecipeCoder.encode(recipe).write(to: url(id), options: .atomic)
    }

    public func load(_ id: String) throws -> Recipe? {
        let file = url(id)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try RecipeCoder.decode(Data(contentsOf: file))
    }

    public func remove(_ id: String) throws {
        let file = url(id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    /// Identifies a file by its content, so an edit survives moving or renaming it.
    public static func contentID(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 1 << 20) ?? Data()
        let size = try handle.seekToEnd()
        return "file-\(size)-" + SHA256.hash(data: head).map { String(format: "%02x", $0) }.joined()
    }
}

extension DraftStore {
    public func modified(_ id: String) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url(id).path)[.modificationDate] as? Date
    }
}
