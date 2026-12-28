import RawlyEngine
import SwiftUI

extension EditorModel {
    /// Looks for faces the first time. After that only the panel opens.
    func openPortrait() {
        guard recipe.portrait == nil else { retouching.showsPortrait = true; return }
        guard let base = previewBase, !retouching.isSearching else { return }
        retouching.isSearching = true
        let engine = RenderEngine.shared
        Task {
            defer { retouching.isSearching = false }
            do {
                var portrait = try await Task.detached(priority: .userInitiated) { try await Portrait.find(in: base, engine: engine) }.value
                guard phase == .ready, tool == .retouch else { return }
                // A gentle start, so the effect is visible at once.
                portrait.skin = 35; portrait.eyes = 25; portrait.teeth = 25; portrait.shine = 25
                apply { $0.portrait = portrait }
                retouching.showsPortrait = true
            } catch AreaFinder.Failure.nothingFound {
                notice = "No face found in this photo."
            } catch {
                notice = "This selection is not available on this device."
            }
        }
    }
}

/// Sliders for all faces of the photo.
struct PortraitPanel: View {
    let model: EditorModel

    var body: some View {
        if let portrait = model.recipe.portrait {
            row("Soften Skin", portrait.skin) { $0.skin = $1 }
            row("Brighten Eyes", portrait.eyes) { $0.eyes = $1 }
            row("Whiten Teeth", portrait.teeth) { $0.teeth = $1 }
            row("Reduce Shine", portrait.shine) { $0.shine = $1 }
            HStack {
                Button("Reset", role: .destructive) { model.apply { $0.portrait = nil }; model.retouching.showsPortrait = false }
                Spacer()
                Button("Done") { model.retouching.showsPortrait = false }
            }
            .buttonStyle(.borderless).frame(minHeight: 32)
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Double, _ set: @escaping (inout Portrait, Double) -> Void) -> some View {
        SliderRow(value: Binding { value } set: { new in model.change { if var p = $0.portrait { set(&p, new); $0.portrait = p } } }, range: 0...100,
                  title: Text(title), valueLabel: value.rounded().formatted(), step: 5, resetValue: 0) { model.endChange() }
    }
}
