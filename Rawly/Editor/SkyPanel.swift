import PhotosUI
import RawlyEngine
import SwiftUI

extension Sky.Kind {
    var title: LocalizedStringResource {
        switch self { case .clouds: "Blue"; case .golden: "Golden"; case .sunset: "Sunset"; case .storm: "Storm"; case .stars: "Stars"; case .photo: "Photo" }
    }
    var symbol: String {
        switch self { case .clouds: "cloud.sun"; case .golden: "sun.haze"; case .sunset: "sunset"; case .storm: "cloud.bolt"; case .stars: "moon.stars"; case .photo: "photo" }
    }
}

extension EditorModel {
    /// Finds the old sky the first time. After that only the panel opens.
    func openSky() {
        guard recipe.sky == nil else { retouching.showsSky = true; return }
        guard let base = previewBase, !retouching.isSearching else { return }
        retouching.isSearching = true
        let engine = RenderEngine.shared
        Task {
            defer { retouching.isSearching = false }
            do {
                let sky = try await Task.detached(priority: .userInitiated) { Sky(area: try await AreaFinder.find(.sky, in: base, engine: engine), in: base, engine: engine) }.value
                guard phase == .ready, tool == .retouch else { return }
                apply { $0.sky = sky }
                retouching.showsSky = true
            } catch AreaFinder.Failure.nothingFound {
                notice = "No sky found in this photo."
            } catch {
                notice = "This selection is not available on this device."
            }
        }
    }
}

struct SkyPanel: View {
    let model: EditorModel
    let isCompact: Bool
    @State private var picksPhoto = false
    @State private var picked: PhotosPickerItem?

    var body: some View {
        if let sky = model.recipe.sky {
            kinds(sky)
            row("Strength", sky.strength, 0...100, reset: 100) { $0.strength = $1 }
            row("Light on the Land", sky.light, 0...100, reset: sky.kind.usualLight) { $0.light = $1 }
            if sky.kind != .photo { row("Clouds", sky.clouds, 0...100, reset: 50) { $0.clouds = $1 } }
            row("Move", sky.position, -100...100, reset: 0) { $0.position = $1 }
            HStack {
                Button("Reset", role: .destructive) { model.apply { $0.sky = nil }; model.retouching.showsSky = false }
                Spacer()
                Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.apply { $0.sky?.isFlipped.toggle() } }.labelStyle(.iconOnly)
                Button("Done") { model.retouching.showsSky = false }
            }
            .buttonStyle(.borderless).frame(minHeight: 32)
            .photosPicker(isPresented: $picksPhoto, selection: $picked, matching: .images)
            .onChange(of: picked) { _, item in
                guard let item else { return }
                picked = nil
                Task {
                    guard let id = await model.storePicture(item) else { return }
                    model.apply { $0.sky?.picture = id; $0.sky?.choose(.photo) }
                }
            }
        }
    }

    @ViewBuilder private func kinds(_ sky: Sky) -> some View {
        let buttons = ForEach(Sky.Kind.allCases, id: \.self) { kind in
            Button {
                if kind == .photo { picksPhoto = true } else { model.apply { $0.sky?.choose(kind) } }
            } label: {
                VStack(spacing: 4) { Image(systemName: kind.symbol).font(.title3).frame(height: 24); Text(kind.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8) }
                    .frame(maxWidth: .infinity).padding(.vertical, 6).padding(.horizontal, 4)
                    .background(RoundedRectangle(cornerRadius: 10).fill(sky.kind == kind ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quinary)))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(sky.kind == kind ? .isSelected : [])
        }
        if isCompact { HStack(spacing: 6) { buttons } } else { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) { buttons } }
    }

    private func row(_ title: LocalizedStringKey, _ value: Double, _ range: ClosedRange<Double>, reset: Double, _ set: @escaping (inout Sky, Double) -> Void) -> some View {
        SliderRow(value: Binding { value } set: { new in model.change { if var s = $0.sky { set(&s, new); $0.sky = s } } }, range: range,
                  title: Text(title), valueLabel: value.rounded().formatted(), step: 5, resetValue: reset) { model.endChange() }
    }
}

extension EditorModel {
    /// Copies a picked photo into the app, for skies and layers.
    func storePicture(_ item: PhotosPickerItem) async -> String? {
        guard let picked = try? await item.loadTransferable(type: PickedPhoto.self) else { notice = "The photo could not be read."; return nil }
        defer { try? FileManager.default.removeItem(at: picked.url) }
        return await storePicture(picked.url)
    }

    func storePicture(_ url: URL) async -> String? {
        let id = await Task.detached(priority: .userInitiated) { try? PictureStore.shared.add(url) }.value
        if id == nil { notice = "The photo could not be read." }
        return id
    }
}
