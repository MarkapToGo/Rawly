import SwiftUI

/// The line between before (left) and after (right). It stays in view while zooming.
struct SplitHandle: View {
    let model: EditorModel
    let padding: EdgeInsets

    /// Horizontal position in view points.
    static func position(_ fraction: CGFloat, photo: CGRect, width: CGFloat) -> CGFloat {
        let low = max(photo.minX, 0), high = max(min(photo.maxX, width), low)
        return low + (high - low) * fraction
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let photo = CanvasLayout.rect(content: model.displaySize, in: size, padding: padding, zoom: model.zoom, offset: model.offset)
            let x = Self.position(model.splitPosition, photo: photo, width: size.width)
            let top = max(photo.minY, 0), bottom = min(photo.maxY, size.height), low = max(photo.minX, 0), high = min(photo.maxX, size.width)
            ZStack {
                Rectangle().fill(.white).frame(width: 2, height: max(bottom - top, 0)).shadow(color: .black.opacity(0.4), radius: 1).position(x: x, y: (top + bottom) / 2)
                Image(systemName: "arrow.left.and.right").font(.footnote.weight(.bold)).foregroundStyle(.black)
                    .frame(width: 34, height: 34).background(.white, in: .circle).shadow(color: .black.opacity(0.35), radius: 3)
                    .position(x: x, y: (top + bottom) / 2)
                // Hidden when the line comes close, so nothing overlaps.
                label("Before").position(x: low + 44, y: top + 24).opacity(x - low > 92 ? 1 : 0)
                label("After").position(x: high - 44, y: top + 24).opacity(high - x > 92 ? 1 : 0)
                Color.clear.contentShape(Rectangle()).frame(width: 44, height: max(bottom - top, 0)).position(x: x, y: (top + bottom) / 2)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("split")).onChanged { value in
                        guard high > low else { return }
                        model.splitPosition = min(max((value.location.x - low) / (high - low), 0), 1)
                    })
                    .accessibilityElement()
                    .accessibilityLabel("Before and After")
                    .accessibilityValue(Text(Double(model.splitPosition), format: .percent.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { model.splitPosition = min(max(model.splitPosition + ($0 == .increment ? 0.1 : -0.1), 0), 1) }
            }
            .coordinateSpace(.named("split"))
        }
    }

    private func label(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.caption.weight(.semibold)).fixedSize().padding(.horizontal, 10).padding(.vertical, 5).glassEffect().allowsHitTesting(false).accessibilityHidden(true)
    }
}
