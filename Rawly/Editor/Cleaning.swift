import RawlyEngine
import SwiftUI

extension EditorModel {
    /// Computes the clean copy once, then the slider mixes it in.
    func startCleaning() {
        guard cleaningProgress == nil, let source, phase == .ready else { return }
        if recipe.cleaning == 0 { apply { $0.cleaning = 80 } }
        let options = recipe.raw, engine = RenderEngine.shared
        cleaningProgress = 0
        Task {
            defer { cleaningProgress = nil }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await Cleaner.prepare(source, options: options, engine: engine) { value in Task { @MainActor in if self.cleaningProgress != nil { self.cleaningProgress = value } } }
                }.value
                await reloadPreview()
            } catch Upscaler.Failure.tooLarge {
                notice = "This photo is too large for AI noise reduction. The normal filter is used."
            } catch {
                // The filter in the pipeline has already taken over.
                notice = "AI noise reduction is not available right now. The normal filter is used."
            }
        }
    }

    /// After opening a photo with such an edit whose clean copy is gone.
    func resumeCleaning() {
        guard recipe.cleaning > 0, let source, Cleaner.isAvailable, !Cleaner.isReady(source, options: recipe.raw) else { return }
        startCleaning()
    }
}

/// A button until the photo is clean, then a slider.
struct CleaningControl: View {
    let model: EditorModel

    var body: some View {
        if let progress = model.cleaningProgress {
            ProgressView(value: progress) { Text("Removing noise…").font(.footnote).foregroundStyle(.secondary) }.frame(minHeight: 32)
        } else if model.recipe.cleaning > 0 {
            SliderRow(value: Binding { model.recipe.cleaning } set: { value in model.change { $0.cleaning = max(value, 0) } }, range: 0...100,
                      title: Text("AI Noise Reduction"), valueLabel: model.recipe.cleaning.rounded().formatted(), step: 5, resetValue: 0) { model.endChange() }
        } else {
            Button("AI Noise Reduction", systemImage: "sparkles") { model.startCleaning() }.buttonStyle(.glass).frame(minHeight: 32)
        }
    }
}
