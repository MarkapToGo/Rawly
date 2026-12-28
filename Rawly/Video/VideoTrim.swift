import RawlyEngine
import SwiftUI

/// The whole video as a strip with two handles for the part that stays.
struct TrimStrip: View {
    let model: VideoModel
    private let height: CGFloat = 52, handle: CGFloat = 18

    @State private var dragStart: ClipRange?

    private var clip: ClipRange { model.clip }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { space in
                let width = max(space.size.width - 2 * handle, 1), length = max(model.duration, 0.1)
                let start = handle + width * clip.start / length, end = handle + width * clip.end / length
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 0) {
                        ForEach(Array(model.strip.enumerated()), id: \.offset) { _, image in
                            Color.clear.overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }.clipped()
                        }
                    }
                    .frame(width: width, height: height)
                    .background(Color(white: 0.2))
                    .clipShape(.rect(cornerRadius: 6))
                    .offset(x: handle)
                    Color.black.opacity(0.6).frame(width: max(start - handle, 0), height: height).offset(x: handle)
                    Color.black.opacity(0.6).frame(width: max(handle + width - end, 0), height: height).offset(x: end)
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                        .frame(width: end - start + 2 * handle, height: height).offset(x: start - handle).allowsHitTesting(false)
                    grip("chevron.compact.left", at: start - handle, label: "Start", seconds: clip.start) { model.moveClip(start: $0, end: nil) } drag: { shift, from in model.moveClip(start: from.start + shift / width * length, end: nil) }
                    grip("chevron.compact.right", at: end, label: "End", seconds: clip.end) { model.moveClip(start: nil, end: $0) } drag: { shift, from in model.moveClip(start: nil, end: from.end + shift / width * length) }
                }
                .coordinateSpace(.named("strip"))
            }
            .frame(height: height)
            HStack {
                Text(verbatim: time(clip.start))
                Spacer()
                Text("Length \(time(clip.end - clip.start))").foregroundStyle(.primary)
                Spacer()
                Text(verbatim: time(clip.end))
            }
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func grip(_ symbol: String, at x: CGFloat, label: LocalizedStringKey, seconds: Double, set: @escaping (Double) -> Void, drag: @escaping (Double, ClipRange) -> Void) -> some View {
        Image(systemName: symbol).font(.body.weight(.bold)).foregroundStyle(.black)
            .frame(width: handle, height: height)
            .background(Color.accentColor, in: .rect(cornerRadius: 6))
            // Easier to catch with a finger.
            .contentShape(Rectangle().inset(by: -12))
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip")).onChanged { value in
                let from = dragStart ?? clip
                dragStart = from
                drag(value.translation.width, from)
            }.onEnded { _ in dragStart = nil; model.endClip() })
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(Text(verbatim: time(seconds)))
            .accessibilityAdjustableAction { direction in
                set(seconds + (direction == .increment ? 0.5 : -0.5))
                model.endClip()
            }
    }

    private func time(_ seconds: Double) -> String { Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1))) }
}

/// Film formats and formats for phones, with the subject kept in the picture.
struct VideoCropPanel: View {
    let model: VideoModel
    var body: some View {
        VStack(spacing: 18) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(CropFormat.allCases) { format in
                    let isActive = model.format == format
                    Button { model.applyCrop(format) } label: {
                        format.title.font(.callout.weight(isActive ? .semibold : .regular)).lineLimit(1).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .foregroundStyle(isActive ? .black : .primary)
                            .background(isActive ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color(white: 0.5, opacity: 0.2)), in: .rect(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            if let position = model.cropPosition {
                SliderRow(value: position, range: 0...100, title: Text("Position"), valueLabel: position.wrappedValue.rounded().formatted(), step: 1, resetValue: 50) { model.endChange() }
            }
            if model.isFindingCrop { ProgressView("Looking for the subject…").controlSize(.small) }
        }
        .padding(.horizontal, 20)
    }
}
