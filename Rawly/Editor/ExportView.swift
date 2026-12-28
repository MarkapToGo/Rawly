import RawlyEngine
import SwiftUI

struct ExportView: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportSettings") private var stored = Data()
    @State private var settings = ExportSettings()
    @State private var result: URL?
    @State private var isWorking = false
    /// Not stored: it takes long and should be a choice every time.
    @State private var enlarge: Int?
    @State private var progress = 0.0
    @State private var movesFile = false
    @State private var message: LocalizedStringResource?

    private enum Preset: String, CaseIterable, Identifiable {
        case full, post, story
        var id: String { rawValue }
        var title: LocalizedStringResource {
            switch self { case .full: "Full Quality"; case .post: "Instagram Post"; case .story: "Instagram Story" }
        }
        var settings: ExportSettings {
            switch self { case .full: .fullQuality; case .post: .instagramPost; case .story: .instagramStory }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        ForEach(Preset.allCases) { preset in
                            Button { settings = preset.settings } label: { Text(preset.title).frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered)
                                .tint(settings == preset.settings ? Color.accentColor : .secondary)
                        }
                    }
                    .font(.callout)
                    .lineLimit(2)
                }
                Section {
                    Picker("Format", selection: $settings.format) {
                        ForEach(ExportSettings.Format.allCases) { Text(verbatim: $0.rawValue.uppercased()).tag($0) }
                    }
                    if settings.format.hasQuality {
                        LabeledContent("Quality") {
                            HStack {
                                Slider(value: $settings.quality, in: 0.3...1).frame(minWidth: 120)
                                Text(settings.quality, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 48, alignment: .trailing)
                            }
                        }
                    }
                    Picker("Long Edge", selection: $settings.longEdge) {
                        Text("Original Size").tag(Int?.none)
                        ForEach([4096, 2048, 1920, 1350, 1080], id: \.self) { Text(verbatim: "\($0) px").tag(Int?.some($0)) }
                    }
                    if settings.longEdge == nil, Upscaler.isAvailable, !Upscaler.factors(for: model.resultSize).isEmpty {
                        Picker("Enlarge", selection: $enlarge) {
                            Text("Off").tag(Int?.none)
                            ForEach(Upscaler.factors(for: model.resultSize), id: \.self) { factor in
                                Text(verbatim: "\(factor)× · \(Int(model.resultSize.width) * factor) × \(Int(model.resultSize.height) * factor)").tag(Int?.some(factor))
                            }
                        }
                    }
                    Picker("Color Space", selection: $settings.space) {
                        Text(verbatim: "Display P3").tag(ExportSettings.Space.displayP3)
                        Text(verbatim: "sRGB").tag(ExportSettings.Space.sRGB)
                    }
                    if model.hasHDR, settings.format.hasQuality { Toggle("Include HDR", isOn: $settings.hdr) }
                }
                Section {
                    Toggle("Camera Data", isOn: $settings.includesMetadata)
                    Toggle("Location", isOn: $settings.includesLocation)
                }
                Section {
                    if isWorking {
                        if enlarge != nil, settings.longEdge == nil { ProgressView(value: progress) { Text("Enlarging…") } } else { HStack { ProgressView().controlSize(.small); Text("Exporting…") } }
                    } else if let result {
                        ShareLink(item: result) { Label("Share…", systemImage: "square.and.arrow.up") }
                        Button("Save File…", systemImage: "folder") { movesFile = true }
                        Button("Add to Photos", systemImage: "photo.badge.plus") { addToPhotos(result) }
                    } else {
                        Button("Export", systemImage: "square.and.arrow.down") { export() }
                    }
                } footer: {
                    if let message { Text(message) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Export")
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 440, height: 520)
        #endif
        .fileMover(isPresented: $movesFile, file: result) { outcome in
            if case .success = outcome { result = nil; message = "File saved." }
        }
        .onAppear { if let saved = try? JSONDecoder().decode(ExportSettings.self, from: stored) { settings = saved } }
        .onChange(of: enlarge) { result = nil; message = nil }
        .onChange(of: settings) { _, new in
            result = nil
            message = nil
            stored = (try? JSONEncoder().encode(new)) ?? Data()
        }
    }

    private func export() {
        isWorking = true
        message = nil
        progress = 0
        Task {
            do { result = try await model.export(settings, enlarge: settings.longEdge == nil ? enlarge : nil) { value in Task { @MainActor in progress = value } } }
            catch PhotosError.missingPicture { message = EditorModel.missingPicture }
            catch Upscaler.Failure.notAvailable { message = "Enlarging is not available right now. It needs the internet once, to load Apple's model." }
            catch { message = "The export failed. Check the free storage and try again." }
            isWorking = false
        }
    }

    private func addToPhotos(_ url: URL) {
        Task {
            do { try await PhotosService.addToLibrary(url); message = "Added to Photos." } catch { message = "The photo could not be added to Photos." }
        }
    }
}
