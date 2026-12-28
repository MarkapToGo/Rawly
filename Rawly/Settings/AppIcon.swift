import SwiftUI

/// The icons to choose from. Raw values are the names of the icon files.
enum AppIcon: String, CaseIterable, Identifiable {
    case split = "AppIcon", lens = "AppIconLens", camera = "AppIconCamera", curve = "AppIconCurve", sparkle = "AppIconSparkle", wheel = "AppIconWheel"
    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self { case .camera: "Camera"; case .lens: "Lens"; case .split: "Split"; case .curve: "Curve"; case .sparkle: "Sparkle"; case .wheel: "Color Wheel" }
    }

    #if os(macOS)
    static var current: AppIcon { UserDefaults.standard.string(forKey: "appIcon").flatMap(AppIcon.init) ?? .split }

    /// macOS has no way to store another icon in a signed app, so it is set at every start.
    static func showOnMac() { NSApplication.shared.applicationIconImage = current == .split ? nil : NSImage(named: current.rawValue + "Picture") }

    func use() async throws {
        UserDefaults.standard.set(rawValue, forKey: "appIcon")
        Self.showOnMac()
    }
    #else
    static var current: AppIcon { UIApplication.shared.alternateIconName.flatMap(AppIcon.init) ?? .split }

    func use() async throws { try await UIApplication.shared.setAlternateIconName(self == .split ? nil : rawValue) }
    #endif
}

struct IconSection: View {
    @State private var current = AppIcon.current
    @State private var failed = false

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8, alignment: .top)], spacing: 14) {
                ForEach(AppIcon.allCases) { icon in
                    Button { choose(icon) } label: {
                        VStack(spacing: 4) {
                            Image(icon.rawValue + "Picture").resizable().scaledToFit().frame(width: 72, height: 72)
                            HStack(spacing: 4) {
                                if icon == current { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                                Text(icon.title).lineLimit(2).multilineTextAlignment(.center)
                            }
                            .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(icon.title))
                    .accessibilityAddTraits(icon == current ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, 6)
        } header: { Text("App Icon") } footer: {
            #if os(macOS)
            Text("In the Dock, your choice appears while the app is open.")
            #endif
        }
        .alert("The icon could not be changed.", isPresented: $failed) { Button("OK") {} }
    }

    private func choose(_ icon: AppIcon) {
        guard icon != current else { return }
        Task { do { try await icon.use(); current = icon } catch { failed = true } }
    }
}
