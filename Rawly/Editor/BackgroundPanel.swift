import CoreImage
import RawlyEngine
import SwiftUI

extension Background.Style {
    var title: LocalizedStringResource { switch self { case .transparent: "Transparent"; case .color: "Color"; case .blur: "Blurred"; case .depth: "Depth" } }
}

extension EditorModel {
    /// Finds what stays, the first time. After that only the panel opens.
    func openBackground() {
        guard recipe.background == nil else { retouching.showsBackground = true; return }
        guard let base = previewBase, !retouching.isSearching else { return }
        retouching.isSearching = true
        let engine = RenderEngine.shared
        Task {
            defer { retouching.isSearching = false }
            do {
                let background = try await Task.detached(priority: .userInitiated) { Background(subject: try await AreaFinder.find(.subject, in: base, engine: engine), in: base, engine: engine) }.value
                guard phase == .ready, tool == .retouch else { return }
                apply { $0.background = background }
                retouching.showsBackground = true
            } catch AreaFinder.Failure.nothingFound {
                notice = "No subject found in this photo."
            } catch {
                notice = "This selection is not available on this device."
            }
        }
    }

    func restoreBackground() {
        apply { $0.background = nil }
        retouching.showsBackground = false
    }

    /// Gray squares show where the photo is transparent. Only on the screen, never in a file.
    static func overSquares(_ image: CIImage) -> CIImage {
        let e = image.extent, squares = CIFilter.checkerboardGenerator()
        squares.color0 = CIColor(red: 0.16, green: 0.16, blue: 0.16)
        squares.color1 = CIColor(red: 0.24, green: 0.24, blue: 0.24)
        squares.width = Float(max(e.width, e.height) / 48)
        squares.sharpness = 1
        return image.composited(over: (squares.outputImage ?? .black).cropped(to: e))
    }
}

/// What is shown instead of the old background.
struct BackgroundPanel: View {
    let model: EditorModel

    var body: some View {
        if let background = model.recipe.background {
            Picker("Background", selection: Binding { background.style } set: { style in model.apply { $0.background?.style = style } }) {
                ForEach(Background.Style.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            switch background.style {
            case .transparent:
                Text("HEIC, PNG and TIFF stay transparent when you export. JPEG and Photos get white.").font(.footnote).foregroundStyle(.secondary)
            case .color:
                ColorPicker("Color", selection: color(background), supportsOpacity: false).frame(minHeight: 32)
            case .depth:
                row("Blur", background.blur, reset: 50) { $0.blur = $1 }
                Text(model.previewBase?.depth == nil ? "This photo has no depth data. The distance is estimated." : "The blur follows the depth data of this photo.").font(.footnote).foregroundStyle(.secondary)
            case .blur:
                row("Blur", background.blur, reset: 50) { $0.blur = $1 }
            }
            row("Soft Edge", background.edge, reset: 4) { $0.edge = $1 }
            HStack {
                Button("Reset", role: .destructive) { model.restoreBackground() }
                Spacer()
                Button("Done") { model.retouching.showsBackground = false }
            }
            .buttonStyle(.borderless).frame(minHeight: 32)
        }
    }

    private func color(_ background: Background) -> Binding<Color> {
        Binding { Color(.sRGB, red: background.red, green: background.green, blue: background.blue) } set: { color in
            let c = color.resolve(in: EnvironmentValues())
            func part(_ value: Float) -> Double { Double(min(max(value, 0), 1)) }
            model.changeWithPause("background color") {
                model.change { $0.background?.red = part(c.red); $0.background?.green = part(c.green); $0.background?.blue = part(c.blue) }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Double, reset: Double, _ set: @escaping (inout Background, Double) -> Void) -> some View {
        SliderRow(value: Binding { value } set: { new in model.change { if var b = $0.background { set(&b, new); $0.background = b } } }, range: 0...100,
                  title: Text(title), valueLabel: value.rounded().formatted(), step: 5, resetValue: reset) { model.endChange() }
    }
}
