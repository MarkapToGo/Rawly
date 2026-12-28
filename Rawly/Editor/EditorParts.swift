import RawlyEngine
import SwiftUI

struct OpenFailedView: View {
    var body: some View {
        ContentUnavailableView("This photo cannot be opened", systemImage: "exclamationmark.triangle",
                               description: Text("The file may be damaged, in an unsupported format, or not available offline."))
    }
}

struct SaveButton: View {
    let model: EditorModel
    let close: () -> Void
    var body: some View {
        Button {
            Task { if await model.save() { close() } }
        } label: {
            if model.isSaving { ProgressView().controlSize(.small) } else { Label("Done", systemImage: "checkmark") }
        }
        .buttonStyle(.glassProminent)
        .disabled(model.isSaving || model.phase == .loading)
    }
}

/// Less common commands.
struct EditorMenu: View {
    @Bindable var model: EditorModel
    var iconHeight: CGFloat?
    var body: some View {
        Menu {
            Button("Copy Edits", systemImage: "doc.on.doc") { EditClipboard.shared.recipe = model.recipe }.disabled(model.recipe.isIdentity)
            if let copied = EditClipboard.shared.recipe {
                Button("Paste Edits", systemImage: "doc.on.clipboard") { model.paste(copied) }
                Button("Paste Edits with Crop", systemImage: "crop") { model.paste(copied, sections: RecipeSection.look.union([.crop])) }
                if !copied.masks.isEmpty { Button("Paste Edits with Masks", systemImage: "circle.dashed") { model.pasteWithMasks(copied) } }
            }
            Divider()
            Button("History and Versions…", systemImage: "clock.arrow.circlepath") { model.showsHistory = true }
            Toggle("Before and After", systemImage: "square.split.2x1", isOn: $model.showsSplit).disabled(model.tool == .crop)
            Divider()
            Toggle("Histogram", systemImage: "chart.bar.xaxis", isOn: $model.showsHistogram)
            Toggle("Clipping Warnings", systemImage: "exclamationmark.triangle", isOn: $model.showsClipping)
            if model.hasHDR { Toggle("Show HDR", systemImage: "sun.max.trianglebadge.exclamationmark", isOn: $model.showsHDR) }
            Divider()
            Button("Reset All Edits", systemImage: "arrow.counterclockwise", role: .destructive) { model.revert() }.disabled(model.recipe.isIdentity)
        } label: {
            // As tall as the neighboring symbols, so the round buttons match.
            Label { Text("More") } icon: { Image(systemName: "ellipsis").frame(minHeight: iconHeight) }
        }
        .menuIndicator(.hidden)
        .disabled(model.phase != .ready)
    }
}

struct AutoButton: View {
    let model: EditorModel
    @State private var showsBetterPhoto = false
    var body: some View {
        Menu("Auto", systemImage: "wand.and.sparkles") {
            Button { showsBetterPhoto = true } label: { Label("Better Photo (Beta)", systemImage: "sparkles"); Text("Look, light and cinematic crop") }
            Button { Task { await model.auto() } } label: { Label("Auto", systemImage: "wand.and.sparkles"); Text("Only light and color") }
        }
            .menuIndicator(.hidden)
            .sheet(isPresented: $showsBetterPhoto) { BetterPhotoView(model: model) }
            #if DEBUG
            .task(id: model.phase) { if model.phase == .ready, SampleMode.sheet == "better" { showsBetterPhoto = true } }
            #endif
            .symbolEffect(.pulse, isActive: model.isAnalyzing)
            .disabled(model.phase != .ready || model.isAnalyzing)
    }
}

/// Extra pages of a tool. They stay out of the way until needed.
enum ToolPage: String, CaseIterable, Identifiable {
    case sliders, curves, mixer, grading
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self { case .sliders: "Sliders"; case .curves: "Curves"; case .mixer: "Color Mixer"; case .grading: "Color Grading" }
    }
    static func pages(of tool: EditorTool) -> [ToolPage] {
        switch tool { case .light: [.sliders, .curves]; case .color: [.sliders, .mixer, .grading]; default: [] }
    }
}

struct WhiteBalanceButton: View {
    @Bindable var model: EditorModel
    var body: some View {
        Toggle(isOn: $model.isPickingWhite) {
            Label(model.isPickingWhite ? "Tap a gray area" : "White Balance", systemImage: "eyedropper")
        }
        .toggleStyle(.button)
    }
}

/// Only shown when the RAW file contains a lens profile.
struct LensCorrectionToggle: View {
    let model: EditorModel
    var body: some View {
        if model.source?.supportsLensCorrection == true {
            Toggle("Lens Correction", isOn: Binding { model.recipe.raw.lensCorrection ?? true } set: { model.setLensCorrection($0) })
                .font(.callout)
        }
    }
}

extension View {
    /// Export sheet, messages and memory handling for both editor layouts.
    func editorPresentation(model: EditorModel, exports: Binding<Bool>) -> some View {
        sheet(isPresented: exports) { ExportView(model: model) }
            #if DEBUG
            .onAppear { if SampleMode.sheet == "export" { exports.wrappedValue = true } }
            #endif
            .alert(Text(model.notice ?? ""), isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) { Button("OK") {} }
            #if !os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in model.releaseMemory() }
            #endif
    }
}
