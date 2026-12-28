import SwiftUI

/// A ruler that moves under the thumb, like in Photos. Double tap resets it.
struct RulerSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let title: Text
    let valueLabel: String
    var step: Double
    let onEnd: () -> Void

    @State private var start: Double?
    @State private var zeroCrossings = 0
    @ScaledMetric private var height: CGFloat = 44
    private let spacing: CGFloat = 8
    private let ticksPerSide = 40.0

    /// One screen-width swipe covers about the whole range.
    private var unitsPerPoint: Double { (range.upperBound - range.lowerBound) / (ticksPerSide * (range.lowerBound < 0 ? 2 : 1)) / spacing }

    var body: some View {
        Canvas { context, size in
            let middle = size.width / 2
            let perTick = unitsPerPoint * spacing
            let first = Int((range.lowerBound / perTick).rounded()), last = Int((range.upperBound / perTick).rounded())
            for tick in first...last {
                let x = middle + CGFloat((Double(tick) * perTick - value) / unitsPerPoint)
                guard x > 0, x < size.width else { continue }
                let isMajor = tick % 10 == 0
                let fade = 1 - pow(abs(x - middle) / middle, 2)
                let h: CGFloat = isMajor ? 16 : 10
                context.fill(Path(CGRect(x: x - 0.5, y: size.height / 2 - h / 2, width: 1, height: h)), with: .color(.primary.opacity((isMajor ? 0.9 : 0.4) * fade)))
                if tick == 0 {
                    context.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: size.height / 2 - 18, width: 5, height: 5)), with: .color(.primary.opacity(fade)))
                }
            }
            context.fill(Path(roundedRect: CGRect(x: middle - 1.25, y: size.height / 2 - 14, width: 2.5, height: 28), cornerRadius: 1.25), with: .color(.accentColor))
        }
        .frame(height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { drag in
            if start == nil { start = value }
            move(to: (start ?? 0) - drag.translation.width * unitsPerPoint)
        }.onEnded { _ in start = nil; onEnd() })
        .onTapGesture(count: 2) { value = 0; zeroCrossings += 1; onEnd() }
        .sensoryFeedback(.impact(weight: .medium), trigger: zeroCrossings)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: valueLabel))
        .accessibilityAdjustableAction { direction in
            move(to: value + (direction == .increment ? step : -step))
            onEnd()
        }
        .accessibilityAction(named: "Reset") { value = 0; onEnd() }
    }

    private func move(to target: Double) {
        var next = min(max(target, range.lowerBound), range.upperBound)
        // A small notch at zero.
        if abs(next) < unitsPerPoint * 4 { next = 0 }
        if next == 0, value != 0 { zeroCrossings += 1 } else if next * value < 0 { zeroCrossings += 1 }
        value = next
    }
}

/// Slider row for the sidebar on Mac and iPad. The bar starts at zero.
struct SliderRow: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let title: Text
    let valueLabel: String
    let step: Double
    var resetValue = 0.0
    let onEnd: () -> Void

    @State private var isActive = false
    @State private var zeroCrossings = 0

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                title.foregroundStyle(.primary)
                Spacer()
                Text(verbatim: valueLabel).monospacedDigit().foregroundStyle(value == resetValue ? .tertiary : .secondary)
            }
            .font(.callout)
            GeometryReader { proxy in
                let width = proxy.size.width - 16
                let position = { (v: Double) in 8 + width * (max(v, range.lowerBound) - range.lowerBound) / (range.upperBound - range.lowerBound) }
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary).frame(height: 4)
                    Capsule().fill(Color.accentColor).frame(width: abs(position(value) - position(0)), height: 4).offset(x: min(position(value), position(0)))
                    Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5)
                        .frame(width: 16, height: 16).scaleEffect(isActive ? 1.15 : 1).offset(x: position(value) - 8)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    // A plain click must not move the value, otherwise a double click could not reset it.
                    guard abs(drag.translation.width) > 1 || isActive else { return }
                    isActive = true
                    var next = range.lowerBound + (drag.location.x - 8) / width * (range.upperBound - range.lowerBound)
                    next = min(max(next, range.lowerBound), range.upperBound)
                    if range.contains(0), abs(position(next) - position(0)) < 3 { next = 0 }
                    if next == 0, value != 0 { zeroCrossings += 1 }
                    value = next
                }.onEnded { _ in
                    if isActive { onEnd() }
                    isActive = false
                })
                .simultaneousGesture(TapGesture(count: 2).onEnded { value = resetValue; onEnd() })
            }
            .frame(height: 22)
        }
        .sensoryFeedback(.alignment, trigger: zeroCrossings)
        .animation(.snappy(duration: 0.15), value: isActive)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: valueLabel))
        .accessibilityAdjustableAction { direction in
            value = min(max(value + (direction == .increment ? step : -step), range.lowerBound), range.upperBound)
            onEnd()
        }
        .accessibilityAction(named: "Reset") { value = resetValue; onEnd() }
    }
}
