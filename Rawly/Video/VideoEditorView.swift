import AVKit
import RawlyEngine
import SwiftUI

/// Presets and color for videos, on every device.
struct VideoEditorView: View {
    let model: VideoModel
    let close: () -> Void

    enum Page: String, CaseIterable, Identifiable {
        case presets, light, color, effects, crop, motion, trim
        var id: String { rawValue }
        var title: LocalizedStringResource { switch self { case .presets: "Presets"; case .light: "Light"; case .color: "Color"; case .effects: "Effects"; case .crop: "Crop"; case .motion: "Motion"; case .trim: "Trim" } }
        var symbol: String { switch self { case .presets: "camera.filters"; case .light: "sun.max"; case .color: "paintpalette"; case .effects: "sparkles"; case .crop: "crop"; case .motion: "gyroscope"; case .trim: "scissors" } }
        var group: Adjustment.Group? { Adjustment.Group(rawValue: rawValue) }
    }

    @State private var page = VideoEditorView.firstPage
    @State private var shelf = PresetShelf.auto
    @State private var asksToDiscard = false
    private var library: PresetLibrary { .shared }

    var body: some View {
        GeometryReader { space in
            let isWide = space.size.width > 700
            let layout = isWide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 0) {
                    topBar
                    picture
                }
                panel.frame(maxWidth: isWide ? 340 : .infinity, maxHeight: isWide ? .infinity : 330)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .overlay { if let progress = model.saveProgress { saving(progress) } }
        .onDisappear { model.player.pause() }
        .alert(Text(model.notice ?? ""), isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) { Button("OK") {} }
        #if os(macOS)
        .navigationTitle(Text("Video"))
        #else
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
        #endif
    }

    private static var firstPage: Page {
        #if DEBUG
        UserDefaults.standard.string(forKey: "page").flatMap(Page.init) ?? .presets
        #else
        .presets
        #endif
    }

    private var topBar: some View {
        GlassEffectContainer {
            HStack(spacing: 10) {
                Button("Close", systemImage: "xmark") { if model.hasChanges { asksToDiscard = true } else { close() } }
                    .confirmationDialog("Discard the changes to this video?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { close() }
                    }
                Spacer()
                Menu("Auto", systemImage: "wand.and.sparkles") {
                    Button { Task { await model.betterVideo() } } label: { Label("Better Video (Beta)", systemImage: "sparkles"); Text("Look, light and cinematic crop") }
                    Button { Task { await model.auto() } } label: { Label("Auto", systemImage: "wand.and.sparkles"); Text("Only light and color") }
                }
                .menuIndicator(.hidden)
                .symbolEffect(.pulse, isActive: model.isAnalyzing)
                .disabled(model.phase != .ready || model.isAnalyzing)
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.history.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { model.redo() }.disabled(!model.history.canRedo)
                Spacer()
                Button(model.isAsset ? "Done" : "Save to Photos", systemImage: model.isAsset ? "checkmark" : "square.and.arrow.down") {
                    Task { if await model.save() { close() } }
                }
                .buttonStyle(.glassProminent)
                .disabled(model.phase != .ready)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .labelStyle(.iconOnly)
            .controlSize(.large)
        }
        .disabled(model.isSaving)
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private var picture: some View {
        ZStack {
            switch model.phase {
            case .loading: ProgressView().controlSize(.large)
            case .failed: ContentUnavailableView("This video cannot be opened", systemImage: "exclamationmark.triangle", description: Text("The file may be damaged, in an unsupported format, or not available offline."))
            case .ready:
                VideoPlayer(player: model.player)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "square.split.2x1").font(.body).padding(11).glassEffect(.regular.interactive(), in: .circle).padding(10)
                            .onLongPressGesture(minimumDuration: 60, maximumDistance: 40) {} onPressingChanged: { model.showsOriginal = $0 }
                            .accessibilityElement()
                            .accessibilityLabel("Show Original")
                            .accessibilityAddTraits(.isToggle)
                            .accessibilityAction { model.showsOriginal.toggle() }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Controls

    private var panel: some View {
        VStack(spacing: 12) {
            tools
            switch page {
            case .crop: ScrollView { VideoCropPanel(model: model) }
            case .motion: ScrollView { MotionPanel(model: model) }
            case .trim: TrimStrip(model: model).padding(.horizontal, 20).padding(.top, 14)
            default: if let group = page.group { sliders(group) } else { presets }
            }
        }
        .padding(.vertical, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.11))
        .disabled(model.phase != .ready || model.isSaving)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            ForEach(Page.allCases) { item in
                Button { page = item } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.body).frame(height: 22)
                        Text(item.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(page == item ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
    }

    private func sliders(_ group: Adjustment.Group) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(group.adjustments) { item in
                    SliderRow(value: model.value(item), range: item.range, title: Text(item.title), valueLabel: item.label(model.recipe[item]), step: item.step) { model.endChange() }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var items: [Look] {
        switch shelf {
        case .auto: model.looks
        case .favorites: library.all.filter { library.favorites.contains($0.id) }.map { Look(id: $0.id, preset: $0) }
        case .own: library.own.map { Look(id: $0.id, preset: $0) }
        case .group(let group): Preset.builtIn.filter { $0.group == group }.map { Look(id: $0.id, preset: $0) }
        }
    }

    private struct ThumbnailKey: Hashable { let ids: [String]; let base: Recipe }

    private var presets: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("Presets", selection: $shelf) { ForEach(PresetShelf.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.menu)
                    .labelsHidden()
                Spacer()
            }
            .padding(.horizontal)
            ScrollView {
                if items.isEmpty { Text("Nothing here yet").font(.callout).foregroundStyle(.secondary).padding(.top, 20) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 10) { ForEach(items) { tile($0) } }.padding(.horizontal)
            }
            if let look = model.recipe.look {
                SliderRow(value: model.strength, range: 0...100, title: Text("Strength"), valueLabel: look.strength.formatted(.percent.precision(.fractionLength(0))), step: 5, resetValue: 100) { model.endChange() }
                    .padding(.horizontal, 20)
            }
        }
        .task(id: ThumbnailKey(ids: items.map(\.id), base: model.recipe.withoutLook)) {
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { model.renderThumbnails(for: items) }
        }
    }

    private func tile(_ look: Look) -> some View {
        let isActive = model.isActive(look)
        return Button { model.applyLook(look) } label: {
            VStack(spacing: 4) {
                Color(white: 0.5, opacity: 0.2)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .overlay { if let image = model.thumbnails[look.id] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: isActive ? 2.5 : 0) }
                Text(verbatim: look.preset.title).font(.caption2).lineLimit(1).foregroundStyle(isActive ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: look.preset.title))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }

    private func saving(_ progress: Double) -> some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: progress) { Text("Saving Video…") }.frame(width: 220)
                Button("Cancel") { model.cancelSave() }.buttonStyle(.glass)
            }
            .padding(24)
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
        }
    }
}
