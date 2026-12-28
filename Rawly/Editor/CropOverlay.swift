import RawlyEngine
import SwiftUI

enum CropAspect: String, CaseIterable, Identifiable {
    case free, original, square, r4x5, r5x7, r2x3, r3x4, r9x16, wide, scope
    var id: String { rawValue }

    var title: Text {
        switch self {
        case .free: Text("Free")
        case .original: Text("Original Ratio")
        case .square: Text("Square")
        case .r4x5: Text(verbatim: "4:5")
        case .r5x7: Text(verbatim: "5:7")
        case .r2x3: Text(verbatim: "2:3")
        case .r3x4: Text(verbatim: "3:4")
        case .r9x16: Text(verbatim: "9:16")
        case .wide: Text(verbatim: "1.85:1")
        case .scope: Text(verbatim: "2.39:1")
        }
    }

    /// Width divided by height, turned to match the orientation of the photo.
    func ratio(for frame: CGSize, isLandscape: Bool) -> CGFloat? {
        let portrait: CGFloat
        switch self {
        case .free: return nil
        case .original: return frame.width / max(frame.height, 1)
        case .square: return 1
        case .r4x5: portrait = 4 / 5
        case .r5x7: portrait = 5 / 7
        case .r2x3: portrait = 2 / 3
        case .r3x4: portrait = 3 / 4
        case .r9x16: portrait = 9 / 16
        case .wide: return 1.85
        case .scope: return 2.39
        }
        return isLandscape ? 1 / portrait : portrait
    }
}

/// All values are fractions of the frame, origin at the top left.
enum CropMath {
    static let minimum: CGFloat = 0.05

    /// `ratio` is width / height of the unit rectangle, so it already contains the shape of the frame.
    static func resize(_ start: CGRect, edges: Edge.Set, by d: CGSize, ratio: CGFloat?) -> CGRect {
        var x0 = start.minX, x1 = start.maxX, y0 = start.minY, y1 = start.maxY
        if edges.contains(.leading) { x0 = min(max(x0 + d.width, 0), x1 - minimum) }
        if edges.contains(.trailing) { x1 = max(min(x1 + d.width, 1), x0 + minimum) }
        if edges.contains(.top) { y0 = min(max(y0 + d.height, 0), y1 - minimum) }
        if edges.contains(.bottom) { y1 = max(min(y1 + d.height, 1), y0 + minimum) }
        guard let ratio else { return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) }

        let isVertical = edges == .top || edges == .bottom
        var width = isVertical ? (y1 - y0) * ratio : x1 - x0
        // The side opposite to the handle stays in place.
        let roomX = edges.contains(.leading) ? start.maxX : edges.contains(.trailing) ? 1 - start.minX : 2 * min(start.midX, 1 - start.midX)
        let roomY = edges.contains(.top) ? start.maxY : edges.contains(.bottom) ? 1 - start.minY : 2 * min(start.midY, 1 - start.midY)
        width = min(width, roomX, roomY * ratio)
        let height = width / ratio
        let x = edges.contains(.leading) ? start.maxX - width : edges.contains(.trailing) ? start.minX : start.midX - width / 2
        let y = edges.contains(.top) ? start.maxY - height : edges.contains(.bottom) ? start.minY : start.midY - height / 2
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func move(_ start: CGRect, by d: CGSize) -> CGRect {
        CGRect(x: min(max(start.minX + d.width, 0), 1 - start.width), y: min(max(start.minY + d.height, 0), 1 - start.height), width: start.width, height: start.height)
    }

    /// Largest rectangle with this ratio around the middle of the current crop.
    static func fit(_ ratio: CGFloat, around crop: CGRect) -> CGRect {
        let width = min(1, ratio), height = width / ratio
        return move(CGRect(x: crop.midX - width / 2, y: crop.midY - height / 2, width: width, height: height), by: .zero)
    }
}

struct CropOverlay: View {
    let model: EditorModel
    let aspect: CropAspect
    let padding: EdgeInsets
    @State private var start: CGRect?

    var body: some View {
        GeometryReader { proxy in
            let frame = CanvasLayout.rect(content: model.displaySize, in: proxy.size, padding: padding)
            let crop = model.recipe.geometry.crop
            let rect = CGRect(x: frame.minX + crop.minX * frame.width, y: frame.minY + crop.minY * frame.height, width: crop.width * frame.width, height: crop.height * frame.height)
            ZStack {
                Path { $0.addRect(CGRect(origin: .zero, size: proxy.size)); $0.addRect(rect) }
                    .fill(Color.canvas.opacity(start == nil ? 0.8 : 0.5), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                Path { path in
                    path.addRect(rect)
                    for i in 1...2 {
                        let t = CGFloat(i) / 3
                        path.move(to: CGPoint(x: rect.minX + rect.width * t, y: rect.minY)); path.addLine(to: CGPoint(x: rect.minX + rect.width * t, y: rect.maxY))
                        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * t)); path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * t))
                    }
                }
                .stroke(.white.opacity(0.55), lineWidth: 0.75)
                .allowsHitTesting(false)
                corners(rect).stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .square)).allowsHitTesting(false)

                Color.clear.contentShape(Rectangle())
                    .frame(width: max(rect.width - 44, 1), height: max(rect.height - 44, 1)).position(x: rect.midX, y: rect.midY)
                    .gesture(drag(frame) { CropMath.move($0, by: $1) })
                handle([.top], rect, frame); handle([.bottom], rect, frame); handle([.leading], rect, frame); handle([.trailing], rect, frame)
                handle([.top, .leading], rect, frame); handle([.top, .trailing], rect, frame)
                handle([.bottom, .leading], rect, frame); handle([.bottom, .trailing], rect, frame)
            }
        }
        .accessibilityHidden(true)
    }

    private func corners(_ r: CGRect) -> Path {
        Path { path in
            let l = min(20, r.width / 3, r.height / 3)
            for (x, y, dx, dy) in [(r.minX, r.minY, l, l), (r.maxX, r.minY, -l, l), (r.maxX, r.maxY, -l, -l), (r.minX, r.maxY, l, -l)] {
                path.move(to: CGPoint(x: x + dx, y: y)); path.addLine(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
    }

    private func handle(_ edges: Edge.Set, _ rect: CGRect, _ frame: CGRect) -> some View {
        let isSide = edges == .leading || edges == .trailing, isTopOrBottom = edges == .top || edges == .bottom
        return Color.clear.contentShape(Rectangle())
            .frame(width: isTopOrBottom ? max(rect.width - 44, 1) : 44, height: isSide ? max(rect.height - 44, 1) : 44)
            .position(x: edges.contains(.leading) ? rect.minX : edges.contains(.trailing) ? rect.maxX : rect.midX,
                      y: edges.contains(.top) ? rect.minY : edges.contains(.bottom) ? rect.maxY : rect.midY)
            .gesture(drag(frame) { start, delta in
                let ratio = aspect.ratio(for: frame.size, isLandscape: start.width * frame.width >= start.height * frame.height)
                return CropMath.resize(start, edges: edges, by: delta, ratio: ratio.map { $0 * frame.height / frame.width })
            })
    }

    private func drag(_ frame: CGRect, _ edit: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                if start == nil { start = model.recipe.geometry.crop }
                let next = edit(start ?? .zero, CGSize(width: value.translation.width / frame.width, height: value.translation.height / frame.height))
                model.change { $0.geometry.crop = next }
            }
            .onEnded { _ in start = nil; model.endChange() }
    }
}
