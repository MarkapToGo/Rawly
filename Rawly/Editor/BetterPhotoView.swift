import RawlyEngine
import SwiftUI

extension EditorModel {
    /// Applies the result as one step, so one undo brings the photo back.
    func applyBetterPhoto(_ next: Recipe) { apply(StepLabel.better.rawValue) { $0 = next } }
}

extension CropFormat {
    var title: Text {
        switch self {
        case .keep: Text("No Crop")
        case .auto: Text("Auto")
        case .scope: Text(verbatim: "2.39:1")
        case .wide: Text(verbatim: "1.85:1")
        case .hd: Text(verbatim: "16:9")
        case .square: Text("Square")
        case .story: Text(verbatim: "9:16")
        }
    }
}

struct BetaBadge: View {
    var body: some View {
        Text("Beta").font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(.tint).background(.tint.opacity(0.18), in: .capsule)
    }
}

/// Finished versions of the photo: light, color, look, crop and light on the subject in one tap.
struct BetterPhotoView: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var options = BetterPhoto.Options()
    @State private var prepared: Prepared?
    @State private var image: CGImage?
    @State private var original: CGImage?
    @State private var thumbnails: [String: CGImage] = [:]
    @State private var showsOriginal = false

    private struct Prepared: Sendable {
        let analysis: BetterPhoto.Analysis
        let corrected: Recipe
        /// For the large picture and for the small ones.
        let base: BaseImage, small: BaseImage
        let looks: [Preset]

        func recipe(_ options: BetterPhoto.Options, for recipe: Recipe) -> Recipe {
            BetterPhoto.apply(options, analysis, corrected: corrected, to: recipe, source: base.image.extent.size)
        }
    }
    private struct ThumbnailKey: Hashable { let isReady: Bool; let options: BetterPhoto.Options }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                picture
                if let prepared {
                    looks(prepared)
                    settings(prepared)
                }
            }
            .padding(.vertical)
            .toolbar {
                ToolbarItem(placement: .principal) { HStack(spacing: 8) { Text("Better Photo").font(.headline); BetaBadge() }.accessibilityElement(children: .combine) }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", systemImage: "checkmark") {
                        if let prepared { model.applyBetterPhoto(prepared.recipe(options, for: model.recipe)) }
                        dismiss()
                    }
                    .disabled(prepared == nil)
                }
            }
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS)
        .frame(width: 720, height: 720)
        #endif
        .task { await prepare() }
        .onChange(of: options.format) { options.framing = 0 }
        .task(id: options) { await render() }
        .task(id: ThumbnailKey(isReady: prepared != nil, options: thumbnailOptions)) { await renderThumbnails() }
    }

    /// Shows the next good crop.
    @ViewBuilder private var framingButton: some View {
        if let prepared {
            let count = BetterPhoto.framings(options, prepared.analysis, geometry: model.recipe.geometry, source: prepared.base.image.extent.size)
            if count > 1 {
                Button { options.framing = (options.framing + 1) % count } label: {
                    Label { Text(verbatim: "\(options.framing % count + 1)/\(count)").monospacedDigit() } icon: { Image(systemName: "crop") }.font(.callout.weight(.medium))
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Other Crop")
                .accessibilityValue(Text(verbatim: "\(options.framing % count + 1)/\(count)"))
                .padding(10)
            }
        }
    }

    private var picture: some View {
        ZStack {
            if let shown = showsOriginal ? original : image ?? original {
                Image(decorative: shown, scale: 1).resizable().scaledToFit().clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topLeading) {
                        if showsOriginal { Text("Original").font(.caption.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 5).glassEffect().padding(10) }
                    }
                    .onLongPressGesture(minimumDuration: 60, maximumDistance: 40) {} onPressingChanged: { showsOriginal = $0 }
                    .accessibilityElement()
                    .accessibilityLabel("Preview")
                    .accessibilityHint("Hold to see the original.")
                    .overlay(alignment: .bottomTrailing) { framingButton }
            }
            if prepared == nil { ProgressView("Looking at the photo…").padding(20).glassEffect(.regular, in: .rect(cornerRadius: 18)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal)
        .animation(.smooth(duration: 0.25), value: options)
    }

    private func looks(_ prepared: Prepared) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                tile(nil, title: String(localized: "Natural"))
                ForEach(prepared.looks) { tile($0.id, title: $0.title) }
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func tile(_ id: String?, title: String) -> some View {
        let isSelected = options.look == id
        return Button { options.look = id } label: {
            VStack(spacing: 6) {
                Color.secondary.opacity(0.15)
                    .overlay { if let image = thumbnails[id ?? ""] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .frame(width: 118, height: 66)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.tint, lineWidth: isSelected ? 2.5 : 0) }
                Text(verbatim: title).font(.caption).lineLimit(1).frame(maxWidth: 118).foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func settings(_ prepared: Prepared) -> some View {
        VStack(spacing: 14) {
            Picker("Crop", selection: $options.format) { ForEach(CropFormat.cinema) { $0.title.tag($0) } }
                .pickerStyle(.segmented)
                .labelsHidden()
            Toggle("Light on the Subject", isOn: Binding { options.lightsSubject && prepared.analysis.hasSubject } set: { options.lightsSubject = $0 }).disabled(!prepared.analysis.hasSubject)
            if prepared.analysis.sky != nil { Toggle("Richer Sky", isOn: $options.enhancesSky) }
            HStack(spacing: 14) {
                Text("Strength")
                Slider(value: $options.strength, in: 0...1) { Text("Strength") }.labelsHidden()
                Text(options.strength, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
            }
            .disabled(options.look == nil)
        }
        .font(.callout)
        .padding(.horizontal)
    }

    // MARK: Work

    private func prepare() async {
        guard prepared == nil, let preview = model.previewBase else { return }
        let engine = RenderEngine.shared, recipe = model.recipe
        if recipe.geometry.crop != CGRect(x: 0, y: 0, width: 1, height: 1) { options.format = .keep }
        original = await Task.detached { engine.thumbnail(engine.reduced(preview, longEdge: 1400) ?? preview, recipe: recipe) }.value
        let result = await Task.detached(priority: .userInitiated) { () -> Prepared? in
            guard let base = engine.reduced(preview, longEdge: 1400), let small = engine.reduced(preview, longEdge: 360) else { return nil }
            let analysis = await BetterPhoto.analyze(base, geometry: recipe.geometry, engine: engine)
            let corrected = BetterPhoto.corrected(analysis, recipe, base: base, engine: engine)
            return Prepared(analysis: analysis, corrected: corrected, base: base, small: small, looks: BetterPhoto.looks(for: analysis, corrected: corrected, base: base, engine: engine))
        }.value
        guard let result, !Task.isCancelled else { return }
        prepared = result
        options.look = result.looks.first?.id
        await render()
    }

    private func render() async {
        guard let prepared else { return }
        let recipe = prepared.recipe(options, for: model.recipe), wanted = options
        let next = await Task.detached(priority: .userInitiated) { RenderEngine.shared.thumbnail(prepared.base, recipe: recipe) }.value
        if wanted == options { image = next }
    }

    /// The small pictures show the crop and the strength, but not which look is selected.
    private var thumbnailOptions: BetterPhoto.Options { var o = options; o.look = nil; return o }

    private func renderThumbnails() async {
        guard let prepared else { return }
        // Moving a slider should not start all of them again and again.
        try? await Task.sleep(for: .milliseconds(120))
        for id in [nil] + prepared.looks.map({ Optional($0.id) }) {
            guard !Task.isCancelled else { return }
            var options = thumbnailOptions
            options.look = id
            let recipe = prepared.recipe(options, for: model.recipe)
            thumbnails[id ?? ""] = await Task.detached(priority: .utility) { RenderEngine.shared.thumbnail(prepared.small, recipe: recipe) }.value
        }
    }
}
