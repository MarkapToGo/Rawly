import PhotosUI
import RawlyEngine
import SwiftUI

/// Something to tap in the preset list: a preset, or a preset on top of Auto.
struct Look: Identifiable, Hashable {
    let id: String
    let preset: Preset
    /// Set for Auto Looks: the photo after Auto.
    var corrected: Recipe?

    func apply(to recipe: Recipe) -> Recipe {
        var result = recipe
        result.apply(preset, id: id, corrected: corrected)
        return result
    }
}

/// My presets and favorites, shared by all windows.
@Observable
final class PresetLibrary {
    static let shared = PresetLibrary()
    private(set) var store = try? PresetStore(folder: URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "app.rawly.editor").appending(path: "Presets"))
    var failed = false

    var own: [Preset] { store?.presets ?? [] }
    var favorites: Set<String> { store?.favorites ?? [] }
    var all: [Preset] { own + Preset.builtIn }

    func edit(_ change: (inout PresetStore) throws -> Void) {
        guard var copy = store else { failed = true; return }
        do { try change(&copy); store = copy } catch { failed = true }
    }
}

/// The recipe that was copied last, for pasting onto other photos.
@Observable
final class EditClipboard {
    static let shared = EditClipboard()
    var recipe: Recipe?
}

enum PresetShelf: Hashable, CaseIterable, Identifiable {
    case auto, favorites, own, group(Preset.Group)
    static var allCases: [PresetShelf] { [.auto, .favorites, .own] + Preset.Group.allCases.map(PresetShelf.group) }
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .auto: "Auto Looks"
        case .favorites: "Favorites"
        case .own: "My Presets"
        case .group(.film): "Film"
        case .group(.cinematic): "Cinematic"
        case .group(.night): "Night and Neon"
        case .group(.travel): "Travel and City"
        case .group(.vintage): "Old Camera"
        case .group(.occasion): "Occasions"
        case .group(.clean): "Clean and Natural"
        case .group(.mono): "Black and White"
        }
    }
}

extension Preset {
    /// Built-in names are translated, my own names stay as I wrote them.
    var title: String { group == nil ? name : String(localized: String.LocalizationValue(name)) }
}

extension RecipeSection {
    var title: LocalizedStringResource {
        switch self {
        case .light: "Light"
        case .color: "Color"
        case .curves: "Curves"
        case .mixer: "Color Mixer"
        case .grading: "Color Grading"
        case .detail: "Detail"
        case .effects: "Effects"
        case .masks: "Masks"
        case .retouch: "Retouch"
        case .crop: "Crop"
        }
    }
}

struct PresetPanel: View {
    let model: EditorModel
    let isCompact: Bool
    @State private var shelf = PresetShelf.auto
    @State private var isSaving = false
    @State private var isImporting = false
    @State private var picksPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    @State private var renamed: Preset?
    @State private var newName = ""
    private var library: PresetLibrary { .shared }

    private var items: [Look] {
        switch shelf {
        case .auto: model.looks
        case .favorites: library.all.filter { library.favorites.contains($0.id) }.map { Look(id: $0.id, preset: $0) }
        case .own: library.own.map { Look(id: $0.id, preset: $0) }
        case .group(let group): Preset.builtIn.filter { $0.group == group }.map { Look(id: $0.id, preset: $0) }
        }
    }

    private struct ThumbnailKey: Hashable { let ids: [String]; let base: Recipe; let isReady: Bool }

    var body: some View {
        VStack(spacing: isCompact ? 8 : 14) {
            shelves
            if items.isEmpty { empty } else if isCompact { strip } else { grid }
            if let look = model.recipe.look {
                SliderRow(value: model.strength, range: 0...100, title: Text("Strength"), valueLabel: look.strength.formatted(.percent.precision(.fractionLength(0))), step: 5, resetValue: 100) { model.endChange() }
                    .padding(.horizontal, isCompact ? 24 : 0)
            }
        }
        .task(id: model.phase) { await model.prepareLooks() }
        .task(id: ThumbnailKey(ids: items.map(\.id), base: model.recipe.withoutLook, isReady: model.phase == .ready)) {
            // While a slider moves there is no point in starting over again and again.
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { model.renderThumbnails(for: items) }
        }
        .photosPicker(isPresented: $picksPhoto, selection: $pickedPhoto, matching: .images)
        .onChange(of: pickedPhoto) { _, item in
            guard let item else { return }
            pickedPhoto = nil
            Task { if await model.copyLook(from: item) { shelf = .own } }
        }
        .sheet(isPresented: $isSaving) { SavePresetView(recipe: model.recipe) { shelf = .own } }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.rawlyPreset], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                library.edit { try $0.importPreset(Data(contentsOf: url)) }
            }
            shelf = .own
        }
        .alert("Rename Preset", isPresented: Binding { renamed != nil } set: { if !$0 { renamed = nil } }) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                if var preset = renamed, !newName.isEmpty { preset.name = newName; library.edit { try $0.save(preset) } }
            }
        }
        .alert("The preset could not be read or stored.", isPresented: Bindable(library).failed) { Button("OK") {} }
    }

    private var shelves: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(PresetShelf.allCases) { item in
                        Button { shelf = item } label: { Text(item.title).font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7) }
                            .buttonStyle(.plain)
                            .background(Capsule().fill(shelf == item ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quinary)))
                            .accessibilityAddTraits(shelf == item ? .isSelected : [])
                    }
                }
                .padding(.leading, isCompact ? 20 : 0)
            }
            .scrollIndicators(.hidden)
            Menu("Manage Presets", systemImage: "plus") {
                Button("Copy Look of a Photo…", systemImage: "eyedropper.halffull") { picksPhoto = true }
                Button("Save as Preset…", systemImage: "plus") { isSaving = true }.disabled(model.recipe.isIdentity)
                Button("Import Presets…", systemImage: "square.and.arrow.down") { isImporting = true }
            }
            .labelStyle(.iconOnly)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.trailing, isCompact ? 20 : 0)
        }
    }

    @ViewBuilder private var empty: some View {
        Group {
            switch shelf {
            case .auto: ProgressView()
            case .favorites: Text("Hold a preset to add it to your favorites.")
            case .own: Text("Save an edit as a preset, or copy the look of another photo with the plus button.")
            case .group: EmptyView()
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 104)
    }

    private var strip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) { ForEach(items) { cell($0).frame(width: 78) } }.padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 8)], spacing: 10) { ForEach(items) { cell($0) } }
    }

    private func cell(_ look: Look) -> some View {
        let preset = look.preset, isActive = model.isActive(look), isFavorite = library.favorites.contains(preset.id)
        return Button { model.applyLook(look) } label: {
            VStack(spacing: 4) {
                Color(white: 0.5, opacity: 0.2)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { if let image = model.thumbnails[look.id] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: isActive ? 2.5 : 0) }
                    .overlay(alignment: .topTrailing) { if isFavorite { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(.white).shadow(radius: 2).padding(5) } }
                Text(verbatim: preset.title).font(.caption2).lineLimit(1).foregroundStyle(isActive ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: preset.title))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .contextMenu {
            Button { library.edit { try $0.toggleFavorite(preset.id) } } label: {
                if isFavorite { Label("Remove from Favorites", systemImage: "heart.slash") } else { Label("Add to Favorites", systemImage: "heart") }
            }
            if preset.group == nil {
                Button("Rename…", systemImage: "pencil") { newName = preset.name; renamed = preset }
                Button("Move Forward", systemImage: "arrow.left") { library.edit { try $0.move(preset.id, by: -1) } }
                Button("Move Back", systemImage: "arrow.right") { library.edit { try $0.move(preset.id, by: 1) } }
            }
            ShareLink(item: PresetFile(preset: preset), preview: SharePreview(Text(verbatim: preset.title)))
            if preset.group == nil {
                Divider()
                Button("Delete Preset", systemImage: "trash", role: .destructive) { library.edit { try $0.remove(preset.id) } }
            }
        }
    }
}

private extension Recipe {
    /// The same picture, without remembering which preset made it.
    var withFixedLook: Recipe {
        var result = Recipe()
        for section in RecipeSection.allCases { result.paste(self, sections: [section]) }
        return result
    }
}

struct SavePresetView: View {
    let recipe: Recipe
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sections = RecipeSection.look

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $name) }
                Section("Included Settings") {
                    ForEach(RecipeSection.allCases.filter { $0 != .crop && $0 != .masks && $0 != .retouch }) { section in
                        Toggle(isOn: Binding { sections.contains(section) } set: { if $0 { sections.insert(section) } else { sections.remove(section) } }) { Text(section.title) }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Preset")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark") {
                        var stored = Recipe()
                        stored.paste(recipe.withFixedLook, sections: sections)
                        let preset = Preset(name: name.trimmingCharacters(in: .whitespaces), recipe: stored, sections: sections)
                        PresetLibrary.shared.edit { try $0.save(preset) }
                        onSave()
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || sections.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(width: 380, height: 440)
        #endif
    }
}
