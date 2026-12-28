import RawlyEngine
import SwiftUI

extension ColorRange {
    var title: LocalizedStringResource {
        switch self {
        case .red: "Red"; case .orange: "Orange"; case .yellow: "Yellow"; case .green: "Green"
        case .aqua: "Aqua"; case .blue: "Blue"; case .purple: "Purple"; case .magenta: "Magenta"
        }
    }
    var color: Color {
        switch self {
        case .red: Color(red: 0.95, green: 0.27, blue: 0.25); case .orange: Color(red: 0.97, green: 0.56, blue: 0.2)
        case .yellow: Color(red: 0.95, green: 0.83, blue: 0.25); case .green: Color(red: 0.36, green: 0.78, blue: 0.35)
        case .aqua: Color(red: 0.25, green: 0.8, blue: 0.8); case .blue: Color(red: 0.27, green: 0.5, blue: 0.97)
        case .purple: Color(red: 0.6, green: 0.38, blue: 0.95); case .magenta: Color(red: 0.92, green: 0.35, blue: 0.75)
        }
    }
}

struct MixerPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(ColorRange.allCases) { range in
                    let isSelected = model.mixerRange == range
                    Button { model.mixerRange = range } label: {
                        Circle().fill(range.color).frame(width: 22, height: 22)
                            .padding(4).overlay { Circle().strokeBorder(.white, lineWidth: isSelected ? 2 : 0) }
                            .overlay(alignment: .bottom) { if model.recipe.mixer[range] != MixerValue() { Circle().fill(.white).frame(width: 4, height: 4).offset(y: 5) } }
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(range.title))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Toggle("Pick from Photo", systemImage: "eyedropper", isOn: $model.isPickingRange).toggleStyle(.button).labelStyle(.iconOnly)
            }
            row("Hue", \.hue)
            row("Saturation", \.saturation)
            row("Luminance", \.luminance)
        }
    }

    private func row(_ title: LocalizedStringResource, _ path: WritableKeyPath<MixerValue, Double>) -> some View {
        let range = model.mixerRange, value = model.recipe.mixer[range][keyPath: path]
        return SliderRow(value: Binding { value } set: { new in model.change { $0.mixer[range][keyPath: path] = new.rounded() } }, range: -100...100, title: Text(title), valueLabel: signed(value), step: 5) { model.endChange() }
    }
}

private func signed(_ value: Double) -> String { value.rounded().formatted(.number.sign(strategy: .always(includingZero: false))) }

extension Grading.Zone {
    var title: LocalizedStringResource {
        switch self { case .shadows: "Shadows"; case .midtones: "Midtones"; case .highlights: "Highlights"; case .global: "Global" }
    }
}

struct GradingPanel: View {
    let model: EditorModel
    var isCompact = false
    @State private var zone = Grading.Zone.shadows

    var body: some View {
        VStack(spacing: 12) {
            Picker("Range", selection: $zone) { ForEach(Grading.Zone.allCases) { Text($0.title).tag($0) } }
                .pickerStyle(.segmented)
                .labelsHidden()
            if isCompact {
                HStack(spacing: 18) { wheel.frame(width: 136, height: 136); sliders }
            } else {
                wheel.frame(width: 170, height: 170)
                sliders
            }
        }
    }

    private var wheel: some View {
        let path = zone.path, value = model.recipe.grading[keyPath: path]
        return ColorWheel(wheel: value) { new in model.change { $0.grading[keyPath: path] = new } } onEnd: { model.endChange() }
            .accessibilityElement()
            .accessibilityLabel(Text(zone.title))
            .accessibilityValue(Text(verbatim: "\(Int(value.hue))°, \(Int(value.amount)) %"))
            .accessibilityAdjustableAction { direction in
                model.apply { $0.grading[keyPath: path].amount = min(max(value.amount + (direction == .increment ? 5 : -5), 0), 100) }
            }
    }

    private var sliders: some View {
        let path: WritableKeyPath<Grading, GradingWheel> = zone.path
        return VStack(spacing: isCompact ? 2 : 10) {
            row("Luminance", path.appending(path: \.luminance), -100...100, reset: 0)
            row("Blending", \.blending, 0...100, reset: 50)
            row("Balance", \.balance, -100...100, reset: 0)
        }
    }

    private func row(_ title: LocalizedStringResource, _ path: WritableKeyPath<Grading, Double>, _ range: ClosedRange<Double>, reset: Double) -> some View {
        let value = model.recipe.grading[keyPath: path]
        return SliderRow(value: Binding { value } set: { new in model.change { $0.grading[keyPath: path] = new.rounded() } }, range: range, title: Text(title),
                         valueLabel: range.lowerBound < 0 ? signed(value) : value.formatted(.number.precision(.fractionLength(0))), step: 5, resetValue: reset) { model.endChange() }
    }
}

/// Direction is the hue, distance from the center the amount. Double tap resets it.
private struct ColorWheel: View {
    let wheel: GradingWheel
    let change: (GradingWheel) -> Void
    let onEnd: () -> Void

    /// The same hues as the engine: Oklab with fixed brightness.
    private static let colors: [Color] = stride(from: 0, through: 360, by: 15).map { degrees in
        let a = cos(Double(degrees) * .pi / 180) * 0.13, b = sin(Double(degrees) * .pi / 180) * 0.13, l = 0.72
        let c = [l + 0.3963377774 * a + 0.2158037573 * b, l - 0.1055613458 * a - 0.0638541728 * b, l - 0.0894841775 * a - 1.2914855480 * b].map { $0 * $0 * $0 }
        return Color(.sRGBLinear, red: 4.0767416621 * c[0] - 3.3077115913 * c[1] + 0.2309699292 * c[2],
                     green: -1.2684380046 * c[0] + 2.6097574011 * c[1] - 0.3413193965 * c[2], blue: -0.0041960863 * c[0] - 0.7034186147 * c[1] + 1.7076147010 * c[2])
    }

    var body: some View {
        GeometryReader { proxy in
            let radius = min(proxy.size.width, proxy.size.height) / 2, center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            let angle = wheel.hue * .pi / 180, distance = wheel.amount / 100 * (radius - 10)
            ZStack {
                // Hues run counterclockwise, like in the engine.
                Circle().fill(AngularGradient(colors: Self.colors.reversed(), center: .center))
                Circle().fill(RadialGradient(colors: [Color(white: 0.45), Color(white: 0.45, opacity: 0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1)
                Circle().strokeBorder(.white, lineWidth: 2.5).background(Circle().fill(.black.opacity(0.25))).frame(width: 20, height: 20).shadow(radius: 1.5)
                    .position(x: center.x + cos(angle) * distance, y: center.y - sin(angle) * distance)
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                let dx = value.location.x - center.x, dy = center.y - value.location.y
                var new = wheel
                new.amount = min(hypot(dx, dy) / (radius - 10) * 100, 100).rounded()
                if new.amount > 0 { new.hue = (atan2(dy, dx) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
                change(new)
            }.onEnded { _ in onEnd() })
            .simultaneousGesture(TapGesture(count: 2).onEnded { change(GradingWheel(luminance: wheel.luminance)); onEnd() })
        }
    }
}
