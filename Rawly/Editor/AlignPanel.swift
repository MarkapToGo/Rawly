import RawlyEngine
import SwiftUI

/// The two parts of the crop tool.
enum CropPart: CaseIterable {
    case crop, align
    var title: LocalizedStringKey { self == .crop ? "Crop" : "Align" }
}

struct CropPartPicker: View {
    @Binding var part: CropPart
    var body: some View {
        Picker("Crop", selection: $part) { ForEach(CropPart.allCases, id: \.self) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented).labelsHidden()
    }
}

extension EditorModel {
    /// Moves the crop so that a face, an animal or whatever stands out is in the middle.
    func centerSubject() async {
        guard phase == .ready, let base = previewBase else { return }
        let geometry = recipe.geometry, engine = RenderEngine.shared
        let focus = await Task.detached(priority: .userInitiated) { await Composer.focus(in: base, geometry: geometry, engine: engine) }.value
        // Something else changed in the meantime.
        guard phase == .ready, recipe.geometry == geometry else { return }
        guard let focus else { notice = "No clear subject found."; return }
        apply { $0.geometry.center(on: focus) }
    }
}

/// Where the photo sits in its frame.
struct AlignPanel: View {
    let model: EditorModel
    @State private var isSearching = false

    var body: some View {
        let geometry = model.recipe.geometry
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button { isSearching = true; Task { await model.centerSubject(); isSearching = false } } label: { Label("Center Subject", systemImage: "scope") }
                    .disabled(isSearching)
                Spacer(minLength: 0)
                Button("Center Horizontally", systemImage: "align.horizontal.center") { model.apply { $0.geometry.cropShiftX = 0 } }.labelStyle(.iconOnly)
                    .disabled(!geometry.canShiftX || abs(geometry.cropShiftX) < 0.5)
                Button("Center Vertically", systemImage: "align.vertical.center") { model.apply { $0.geometry.cropShiftY = 0 } }.labelStyle(.iconOnly)
                    .disabled(!geometry.canShiftY || abs(geometry.cropShiftY) < 0.5)
            }
            .buttonStyle(.glass)
            row("Frame Size", \.cropSize, 5...100)
            row("Left and Right", \.cropShiftX, -100...100).disabled(!geometry.canShiftX)
            row("Up and Down", \.cropShiftY, -100...100).disabled(!geometry.canShiftY)
            if !geometry.canShiftX, !geometry.canShiftY {
                Text("Make the frame smaller to move the photo in it.").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ path: WritableKeyPath<Geometry, Double>, _ range: ClosedRange<Double>) -> some View {
        let value = model.recipe.geometry[keyPath: path]
        return SliderRow(value: Binding { model.recipe.geometry[keyPath: path] } set: { new in model.change { $0.geometry[keyPath: path] = new } }, range: range, title: Text(title),
                         valueLabel: value.rounded().formatted(), step: 1, resetValue: path == \.cropSize ? 100 : 0) { model.endChange() }
    }
}
