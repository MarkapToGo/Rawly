import RawlyEngine
import SwiftUI

/// Steps whose name cannot be read from the values.
enum StepLabel: String {
    case auto, better, paste, reset
    /// Followed by the name of the version.
    static let version = "version:"
}

extension EditorModel {
    struct HistoryRow: Identifiable {
        let id: Int
        let title: String
        let value: String?
    }

    /// Newest first.
    var historyRows: [HistoryRow] {
        let steps = history.steps
        return steps.indices.reversed().map { i in
            guard i > 0 else { return HistoryRow(id: 0, title: String(localized: "Opened"), value: nil) }
            if let label = steps[i].label {
                if label.hasPrefix(StepLabel.version) { return HistoryRow(id: i, title: String(localized: "Version"), value: String(label.dropFirst(StepLabel.version.count))) }
                switch StepLabel(rawValue: label) {
                case .auto: return HistoryRow(id: i, title: String(localized: "Auto"), value: nil)
                case .better: return HistoryRow(id: i, title: String(localized: "Better Photo"), value: nil)
                case .paste: return HistoryRow(id: i, title: String(localized: "Edits Pasted"), value: nil)
                case .reset: return HistoryRow(id: i, title: String(localized: "All Edits Reset"), value: nil)
                case nil: break
                }
            }
            let new = steps[i].value
            switch EditStep.between(steps[i - 1].value, new) {
            case .adjustment(let a): return HistoryRow(id: i, title: String(localized: a.title), value: a.label(new[a]))
            case .preset(let id):
                let plain = id.hasPrefix("look.") ? String(id.dropFirst(5)) : id
                return HistoryRow(id: i, title: String(localized: "Preset"), value: PresetLibrary.shared.all.first { $0.id == plain }?.title)
            case .presetStrength(let s): return HistoryRow(id: i, title: String(localized: "Strength"), value: s.formatted(.percent.precision(.fractionLength(0))))
            case .presetRemoved: return HistoryRow(id: i, title: String(localized: "Preset Removed"), value: nil)
            case .curves: return HistoryRow(id: i, title: String(localized: "Curves"), value: nil)
            case .mixer: return HistoryRow(id: i, title: String(localized: "Color Mixer"), value: nil)
            case .grading: return HistoryRow(id: i, title: String(localized: "Color Grading"), value: nil)
            case .masks: return HistoryRow(id: i, title: String(localized: "Masks"), value: nil)
            case .layers: return HistoryRow(id: i, title: String(localized: "Layers"), value: nil)
            case .retouch: return HistoryRow(id: i, title: String(localized: "Retouch"), value: nil)
            case .portrait: return HistoryRow(id: i, title: String(localized: "Improve Faces"), value: nil)
            case .sky: return HistoryRow(id: i, title: String(localized: "New Sky"), value: nil)
            case .background: return HistoryRow(id: i, title: String(localized: "Background"), value: nil)
            case .cleaning: return HistoryRow(id: i, title: String(localized: "AI Noise Reduction"), value: new.cleaning.rounded().formatted())
            case .crop: return HistoryRow(id: i, title: String(localized: "Crop"), value: nil)
            case .lensCorrection: return HistoryRow(id: i, title: String(localized: "Lens Correction"), value: nil)
            case .reset: return HistoryRow(id: i, title: String(localized: "All Edits Reset"), value: nil)
            case .several: return HistoryRow(id: i, title: String(localized: "Several Settings"), value: nil)
            }
        }
    }
}

/// Named versions and all steps since the photo was opened.
struct HistoryPanel: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var isNaming = false
    @State private var renamed: EditVersion?
    @State private var deleted: EditVersion?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Versions") {
                    ForEach(model.versions) { version in row(version) }
                    Button("Save Version…", systemImage: "plus") { name = String(localized: "Version \(model.versions.count + 1)"); isNaming = true }
                }
                Section("History") {
                    ForEach(model.historyRows) { step in
                        let isCurrent = step.id == model.history.index
                        Button { model.jump(to: step.id) } label: {
                            HStack {
                                Text(verbatim: step.title)
                                Spacer()
                                if let value = step.value { Text(verbatim: value).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).opacity(isCurrent ? 1 : 0).accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        // Undone steps are still there until the next change.
                        .opacity(step.id > model.history.index ? 0.45 : 1)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #else
            .navigationTitle("History and Versions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            #endif
        }
        .frame(minWidth: 300, idealWidth: 320, minHeight: 360, idealHeight: 480)
        .alert("Save Version", isPresented: $isNaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.saveVersion(named: name) }
        }
        .alert("Rename Version", isPresented: Binding { renamed != nil } set: { if !$0 { renamed = nil } }) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let renamed { model.renameVersion(renamed, to: name) } }
        }
        .confirmationDialog("Delete this version? This cannot be undone.", isPresented: Binding { deleted != nil } set: { if !$0 { deleted = nil } }, titleVisibility: .visible) {
            Button("Delete Version", role: .destructive) { if let deleted { model.removeVersion(deleted) } }
        }
        .task(id: model.versions.map(\.id)) { await model.renderVersionThumbnails() }
    }

    private func row(_ version: EditVersion) -> some View {
        Button { model.applyVersion(version) } label: {
            HStack(spacing: 12) {
                Color(white: 0.5, opacity: 0.2)
                    .frame(width: 44, height: 44)
                    .overlay { if let image = model.versionThumbnails[version.id] { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: version.name).lineLimit(1)
                    Text(version.date, format: .dateTime.day().month().hour().minute()).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if version.recipe == model.recipe { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(version.recipe == model.recipe ? .isSelected : [])
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { name = version.name; renamed = version }
            Button("Delete Version…", systemImage: "trash", role: .destructive) { deleted = version }
        }
        .swipeActions {
            // No destructive role: the row stays until the question is answered.
            Button("Delete", systemImage: "trash") { deleted = version }.tint(.red)
            Button("Rename…", systemImage: "pencil") { name = version.name; renamed = version }
        }
    }
}
