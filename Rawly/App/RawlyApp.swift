import RawlyEngine
import SwiftUI

@main
struct RawlyApp: App {
    init() {
        PhotosService.removeLeftovers()
        Task.detached(priority: .userInitiated) { RenderEngine.shared.warmUp() }
        // Rawly once had its own model for removing objects: 3 GB that nothing uses anymore.
        Task.detached(priority: .background) { try? FileManager.default.removeItem(at: .applicationSupportDirectory.appending(path: "app.rawly.editor/Painter")) }
        SpeedTest.runIfAsked()
        #if DEBUG
        SampleMode.prepare()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if os(macOS)
                .onAppear { AppIcon.showOnMac() }
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 1280, height: 820)
        #endif
        .commands { EditorCommands() }

        #if os(macOS)
        Settings { SettingsView().frame(width: 460) }
        #endif
    }
}

enum AppInfo {
    static var name: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "" }
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
}
