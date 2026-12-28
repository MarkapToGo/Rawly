import Photos
import SwiftUI

struct LibrarySidebar: View {
    @Bindable var library: PhotoLibrary

    var body: some View {
        List(selection: Binding(get: { library.section }, set: { if let value = $0 { library.section = value } })) {
            Section("Photos") {
                Label("All Photos", systemImage: "photo.on.rectangle").tag(LibrarySection.all)
                Label("Videos", systemImage: "video").tag(LibrarySection.videos)
                Label("Favorites", systemImage: "heart").tag(LibrarySection.favorites)
                Label("RAW", systemImage: "camera.aperture").tag(LibrarySection.raw)
            }
            if !library.albums.isEmpty {
                Section("Albums") {
                    ForEach(library.albums) { album in
                        Label { Text(verbatim: album.title) } icon: { Image(systemName: "rectangle.stack") }
                            .tag(LibrarySection.album(album.id))
                    }
                }
            }
        }
    }
}

struct PhotoGrid: View {
    let library: PhotoLibrary
    @Bindable var batch: BatchEditor
    @Binding var isSelecting: Bool
    @Binding var selection: Set<String>
    let open: (PHAsset) -> Void
    let openFile: () -> Void
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        Group {
            switch library.status {
            case .authorized, .limited:
                if library.assets.count == 0 {
                    ContentUnavailableView { Label("No Photos", systemImage: "photo") } description: { Text("Photos from this album appear here.") }
                        actions: { Button("Open File…", action: openFile) }
                } else { grid }
            case .notDetermined:
                ProgressView()
            default:
                ContentUnavailableView {
                    Label("No Access to Photos", systemImage: "lock")
                } description: {
                    Text("Allow access in the system settings, or open a single file.")
                } actions: {
                    SettingsLinkButton()
                    Button("Open File…", action: openFile)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            if isSelecting || batch.isRunning { BatchBar(batch: batch, assets: { selectedAssets }, count: selection.count) }
        }
        .alert(Text(batch.result ?? ""), isPresented: Binding { batch.result != nil } set: { if !$0 { batch.result = nil } }) { Button("OK") { isSelecting = false; selection = [] } }
        .alert("This photo has no edits from this app.", isPresented: $nothingToCopy) { Button("OK") {} }
    }

    private var selectedAssets: [PHAsset] {
        var found: [PHAsset] = []
        library.assets.enumerateObjects { asset, _, _ in if selection.contains(asset.localIdentifier) { found.append(asset) } }
        return found
    }

    private func tap(_ asset: PHAsset) {
        guard isSelecting else { return open(asset) }
        if selection.remove(asset.localIdentifier) == nil { selection.insert(asset.localIdentifier) }
    }

    @State private var nothingToCopy = false

    private var cell: CGFloat {
        #if os(macOS)
        Self.minimumCell
        #else
        sizeClass == .regular ? 160 : Self.minimumCell
        #endif
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cell), spacing: 2)], spacing: 2) {
                ForEach(0..<library.assets.count, id: \.self) { index in
                    let asset = library.assets.object(at: index)
                    let isSelected = selection.contains(asset.localIdentifier)
                    Button { tap(asset) } label: {
                        AssetThumbnail(asset: asset, library: library)
                            .overlay { if isSelected { Color.accentColor.opacity(0.18).border(Color.accentColor, width: 3) } }
                            .overlay(alignment: .bottomTrailing) {
                                if isSelecting {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle").font(.title3).symbolRenderingMode(.palette)
                                        .foregroundStyle(isSelected ? .black : .white, isSelected ? Color.accentColor : .white).shadow(radius: 2).padding(6)
                                }
                            }
                    }
                        .buttonStyle(.plain)
                        .disabled(batch.isRunning)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .contextMenu {
                            if asset.hasAdjustments { Button("Copy Edits", systemImage: "doc.on.doc") { Task { nothingToCopy = await !BatchEditor.copyEdits(from: asset) } } }
                            if let recipe = EditClipboard.shared.recipe { Button("Paste Edits", systemImage: "doc.on.clipboard") { batch.run(.paste(recipe), on: [asset]) } }
                        }
                        .id(asset.localIdentifier)
                        .accessibilityLabel(asset.mediaType == .video ? Text("Video, \(asset.creationDate ?? .distantPast, format: .dateTime.day().month().year().hour().minute())") : Text("Photo, \(asset.creationDate ?? .distantPast, format: .dateTime.day().month().year().hour().minute())"))
                }
            }
        }
    }

    #if os(macOS)
    static let minimumCell: CGFloat = 150
    #else
    static let minimumCell: CGFloat = 110
    #endif
}

private struct SettingsLinkButton: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button("Open Settings") {
            #if os(macOS)
            openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
            #else
            openURL(URL(string: UIApplication.openSettingsURLString)!)
            #endif
        }
    }
}

struct AssetThumbnail: View {
    let asset: PHAsset
    let library: PhotoLibrary
    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?
    @State private var request: PHImageRequestID?

    var body: some View {
        Color(white: 0.5, opacity: 0.15)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                if asset.isFavorite {
                    Image(systemName: "heart.fill").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if asset.mediaType == .video {
                    HStack(spacing: 4) {
                        if asset.hasAdjustments { Image(systemName: "slider.horizontal.3") }
                        Text(Duration.seconds(asset.duration), format: .time(pattern: .minuteSecond)).monospacedDigit()
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.white).shadow(radius: 2).padding(6)
                } else if asset.hasAdjustments {
                    Image(systemName: "slider.horizontal.3").font(.caption).foregroundStyle(.white).shadow(radius: 2).padding(6)
                }
            }
            .contentShape(Rectangle())
            .onAppear {
                let side = PhotoGrid.minimumCell * 1.5 * displayScale
                request = library.thumbnail(for: asset, size: CGSize(width: side, height: side)) { image = $0 }
            }
            .onDisappear {
                if let request { library.images.cancelImageRequest(request) }
            }
    }
}
