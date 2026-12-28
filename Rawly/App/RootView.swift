import Photos
import RawlyEngine
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @State private var library = PhotoLibrary()
    @State private var editor: EditorModel?
    @State private var video: VideoModel?
    @State private var picksFile = false
    @State private var showsSettings = false
    @State private var merge: MergeModel?
    @State private var batch = BatchEditor()
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var columns = NavigationSplitViewVisibility.automatic
    #if !os(macOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    private var isCompact: Bool {
        #if os(macOS)
        false
        #else
        sizeClass == .compact
        #endif
    }

    var body: some View {
        content
            .preferredColorScheme(editor == nil && video == nil ? nil : .dark)
            .task { await library.start() }
            .sheet(item: $merge) { MergeView(model: $0) }
            .fileImporter(isPresented: $picksFile, allowedContentTypes: [.image, .rawImage, .movie]) { result in
                if case .success(let url) = result { open(.file(url)) }
            }
            .onOpenURL { open(.file($0)) }
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: \.isFileURL) else { return false }
                open(.file(url))
                return true
            }
            .focusedSceneValue(\.openFile) { picksFile = true }
            .focusedSceneValue(\.editor, editor)
            #if DEBUG
            .onAppear {
                if let file = SampleMode.file, editor == nil {
                    open(.file(file))
                    if let tool = SampleMode.tool { editor?.tool = tool }
                    if let editor { Task { await SampleMode.apply(to: editor) } }
                    if let video { Task { await SampleMode.apply(to: video) } }
                }
                if SampleMode.sheet == "settings" { showsSettings = true }
                merge = SampleMode.merge
                SampleMode.runPhotosTestIfAsked()
                SampleMode.runBatchTestIfAsked()
                SampleMode.runVideoTestIfAsked()
                if UserDefaults.standard.bool(forKey: "select") {
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        isSelecting = true
                        for i in 0..<min(library.assets.count, 3) { selection.insert(library.assets.object(at: i).localIdentifier) }
                    }
                }
            }
            #endif
    }

    @ViewBuilder private var content: some View {
        if isCompact {
            NavigationStack {
                grid
                    .navigationTitle(title)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeadingCompat) { albumMenu }
                        ToolbarItemGroup(placement: .primaryAction) { selectButton; fileButton; settingsButton }
                    }
            }
            #if !os(macOS)
            .fullScreenCover(item: $editor) { model in
                CompactEditorView(model: model) { close() }
            }
            .fullScreenCover(item: $video) { model in
                VideoEditorView(model: model) { close() }
            }
            .sheet(isPresented: $showsSettings) { settingsSheet }
            #endif
        } else {
            NavigationSplitView(columnVisibility: $columns) {
                LibrarySidebar(library: library)
                    .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
                    .navigationTitle(Text(verbatim: AppInfo.name))
                    .onChange(of: library.section) { if editor != nil || video != nil { close() } }
            } detail: {
                if let editor {
                    WideEditorView(model: editor) { close() }
                        .id(editor.item.id)
                } else if let video {
                    VideoEditorView(model: video) { close() }
                        .id(video.id)
                } else {
                    grid
                        .navigationTitle(title)
                        .toolbar {
                            ToolbarItemGroup(placement: .primaryAction) {
                                selectButton
                                fileButton
                                #if !os(macOS)
                                settingsButton
                                #endif
                            }
                        }
                }
            }
            #if !os(macOS)
            .sheet(isPresented: $showsSettings) { settingsSheet }
            #endif
        }
    }

    private var grid: some View {
        PhotoGrid(library: library, batch: batch, isSelecting: $isSelecting, selection: $selection, open: { open(.asset($0)) }, openFile: { picksFile = true })
    }

    private var selectButton: some View {
        Button(isSelecting ? "Done" : "Select", systemImage: isSelecting ? "checkmark" : "checkmark.circle") { isSelecting.toggle(); selection = [] }
            .disabled(!library.isReadable || batch.isRunning)
    }

    private var fileButton: some View {
        Button("Open File…", systemImage: "folder") { picksFile = true }
    }

    private var settingsButton: some View {
        Button("Settings", systemImage: "gearshape") { showsSettings = true }
    }

    private var settingsSheet: some View {
        NavigationStack {
            SettingsView()
                .navigationTitle("Settings")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { showsSettings = false } } }
        }
    }

    private var albumMenu: some View {
        Menu("Albums", systemImage: "rectangle.stack") {
            Picker("Albums", selection: Bindable(library).section) {
                Label("All Photos", systemImage: "photo.on.rectangle").tag(LibrarySection.all)
                Label("Videos", systemImage: "video").tag(LibrarySection.videos)
                Label("Favorites", systemImage: "heart").tag(LibrarySection.favorites)
                Label("RAW", systemImage: "camera.aperture").tag(LibrarySection.raw)
                Divider()
                ForEach(library.albums) { Text(verbatim: $0.title).tag(LibrarySection.album($0.id)) }
            }
            .pickerStyle(.inline)
        }
    }

    private var title: Text {
        switch library.section {
        case .all: Text("All Photos")
        case .videos: Text("Videos")
        case .favorites: Text("Favorites")
        case .raw: Text("RAW")
        case .album(let id): Text(verbatim: library.albums.first { $0.id == id }?.title ?? "")
        }
    }

    private func open(_ item: EditorItem) {
        close()
        let isVideo = switch item {
        case .asset(let asset): asset.mediaType == .video
        case .file(let url): UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
        }
        if isVideo { video = VideoModel(item: item) } else { editor = EditorModel(item: item) }
    }

    private func close() {
        editor?.close()
        editor = nil
        video?.close()
        video = nil
    }
}

extension EditorModel: @MainActor Identifiable { var id: String { item.id } }

extension ToolbarItemPlacement {
    static var topBarLeadingCompat: ToolbarItemPlacement {
        #if os(macOS)
        .navigation
        #else
        .topBarLeading
        #endif
    }
}

// MARK: - Menu bar and keyboard

private struct OpenFileKey: FocusedValueKey { typealias Value = () -> Void }
private struct EditorKey: FocusedValueKey { typealias Value = EditorModel }

extension FocusedValues {
    var openFile: (() -> Void)? { get { self[OpenFileKey.self] } set { self[OpenFileKey.self] = newValue } }
    var editor: EditorModel? { get { self[EditorKey.self] } set { self[EditorKey.self] = newValue } }
}

struct EditorCommands: Commands {
    @FocusedValue(\.openFile) private var openFile
    @FocusedValue(\.editor) private var editor

    private var isReady: Bool { editor?.phase == .ready }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open File…") { openFile?() }.keyboardShortcut("o").disabled(openFile == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save to Photos") { if let editor { Task { _ = await editor.save() } } }
                .keyboardShortcut("s").disabled(!isReady || editor?.isAsset != true || editor?.hasUnsavedChanges != true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { editor?.undo() }.keyboardShortcut("z").disabled(editor?.history.canUndo != true)
            Button("Redo") { editor?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(editor?.history.canRedo != true)
        }
        CommandGroup(after: .pasteboard) {
            Button("Copy Edits") { EditClipboard.shared.recipe = editor?.recipe }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(!isReady)
            Button("Paste Edits") { if let copied = EditClipboard.shared.recipe { editor?.paste(copied) } }
                .keyboardShortcut("v", modifiers: [.command, .option]).disabled(!isReady || EditClipboard.shared.recipe == nil)
        }
        CommandMenu("Photo") {
            Button("Auto") { if let editor { Task { await editor.auto() } } }.keyboardShortcut("u").disabled(!isReady)
            Button("Rotate") { editor?.apply { $0.geometry.rotateClockwise() } }.keyboardShortcut("r").disabled(!isReady)
            Button("Flip") { editor?.apply { $0.geometry.flipHorizontally() } }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!isReady)
            Divider()
            Button("Reset All Edits") { editor?.revert() }.disabled(!isReady || editor?.recipe.isIdentity != false)
        }
        CommandGroup(before: .toolbar) {
            if let editor {
                @Bindable var editor = editor
                Toggle("Show Original", isOn: $editor.showsOriginal).keyboardShortcut("\\", modifiers: [])
                Toggle("Before and After", isOn: $editor.showsSplit).keyboardShortcut("\\", modifiers: .command).disabled(editor.tool == .crop)
                Button("History and Versions…") { editor.showsHistory = true }.keyboardShortcut("y").disabled(!isReady)
                Toggle("Histogram", isOn: $editor.showsHistogram).keyboardShortcut("h", modifiers: [.command, .option])
                Toggle("Clipping Warnings", isOn: $editor.showsClipping).keyboardShortcut("j")
                Button("Zoom to Fit") { editor.zoom = 1; editor.offset = .zero }.keyboardShortcut("0")
                Divider()
            }
        }
    }
}
