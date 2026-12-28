import CoreTransferable
import RawlyEngine
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let rawlyPreset = UTType(exportedAs: "app.rawly.preset", conformingTo: .json)
}

/// A preset as a file for sharing.
nonisolated struct PresetFile: Transferable {
    let preset: Preset

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .rawlyPreset) { item in
            let name = item.preset.name.replacing("/", with: "-")
            let folder = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: name.isEmpty ? "Preset" : name).appendingPathExtension(PresetCoder.fileExtension)
            try PresetCoder.encode(item.preset).write(to: url)
            return SentTransferredFile(url)
        }
    }
}
