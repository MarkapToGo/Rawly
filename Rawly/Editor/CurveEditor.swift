import RawlyEngine
import SwiftUI

extension Curves.Channel {
    var title: LocalizedStringResource {
        switch self { case .master: "All Channels"; case .red: "Red"; case .green: "Green"; case .blue: "Blue" }
    }
    var color: Color {
        switch self { case .master: .white; case .red: .red; case .green: .green; case .blue: Color(red: 0.35, green: 0.55, blue: 1) }
    }
}

/// Tap to add a point, drag to move it, double tap to remove it.
struct CurveEditor: View {
    let model: EditorModel
    @State private var channel = Curves.Channel.master
    @State private var dragged: Int?

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                ForEach(Curves.Channel.allCases) { item in
                    Button { channel = item } label: {
                        Circle().fill(item.color.opacity(channel == item ? 1 : 0.45)).frame(width: 18, height: 18)
                            .padding(5).overlay { Circle().strokeBorder(item.color, lineWidth: channel == item ? 2 : 0) }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.title))
                    .accessibilityAddTraits(channel == item ? .isSelected : [])
                }
                Spacer()
                Button("Reset", systemImage: "arrow.counterclockwise") { model.apply { $0.curves[channel] = [CurvePoint(0, 0), CurvePoint(1, 1)] } }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                    .disabled(model.recipe.curves[channel] == [CurvePoint(0, 0), CurvePoint(1, 1)])
            }
            GeometryReader { proxy in graph(proxy.size) }.padding(6)
        }
    }

    private func graph(_ size: CGSize) -> some View {
        let points = model.recipe.curves[channel]
        let place = { (p: CurvePoint) in CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }
        return ZStack {
            Canvas { context, _ in
                context.translateBy(x: 6, y: 6)
                                var lines = Path()
                for i in 1...3 {
                    let t = CGFloat(i) / 4
                    lines.move(to: CGPoint(x: size.width * t, y: 0)); lines.addLine(to: CGPoint(x: size.width * t, y: size.height))
                    lines.move(to: CGPoint(x: 0, y: size.height * t)); lines.addLine(to: CGPoint(x: size.width, y: size.height * t))
                }
                context.stroke(lines, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
                var curve = Path()
                for i in 0...100 {
                    let x = Double(i) / 100, p = place(CurvePoint(x, Curves.evaluate(points, at: x)))
                    if i == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
                }
                context.stroke(curve, with: .color(channel.color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                for point in points {
                    let c = place(point)
                    context.fill(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(channel.color))
                    context.stroke(Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)), with: .color(.black.opacity(0.6)), lineWidth: 1)
                }
            }
            .padding(-6)
            .background(.black.opacity(0.35), in: .rect(cornerRadius: 8).inset(by: -6))
        }
        .contentShape(Rectangle().inset(by: -10))
        .gesture(SpatialTapGesture(count: 2).onEnded { value in
            guard let i = nearest(points, value.location, place), i > 0, i < points.count - 1 else { return }
            model.apply { var p = $0.curves[channel]; p.remove(at: i); $0.curves[channel] = p }
        })
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { value in drag(value, size, place) }.onEnded { _ in dragged = nil; model.endChange() })
        .accessibilityElement()
        .accessibilityLabel("Curves")
        .accessibilityValue(Text(channel.title))
    }

    private func nearest(_ points: [CurvePoint], _ location: CGPoint, _ place: @escaping (CurvePoint) -> CGPoint) -> Int? {
        let distance = { (i: Int) in hypot(place(points[i]).x - location.x, place(points[i]).y - location.y) }
        return points.indices.min { distance($0) < distance($1) }.flatMap { distance($0) < 26 ? $0 : nil }
    }

    private func drag(_ value: DragGesture.Value, _ size: CGSize, _ place: @escaping (CurvePoint) -> CGPoint) {
        var points = model.recipe.curves[channel]
        let target = CurvePoint(value.location.x / size.width, 1 - value.location.y / size.height)
        if dragged == nil {
            if let hit = nearest(points, value.startLocation, place) { dragged = hit } else {
                // Only a real drag or a touch close to the line creates a point.
                let x = min(max(value.startLocation.x / size.width, 0.02), 0.98)
                let y = Curves.evaluate(points, at: x)
                guard points.count < 12, abs(place(CurvePoint(x, y)).y - value.startLocation.y) < 40 else { return }
                let i = points.firstIndex { $0.x > x } ?? points.count
                points.insert(CurvePoint(x, y), at: i)
                dragged = i
            }
        }
        guard let i = dragged, points.indices.contains(i) else { return }
        guard hypot(value.translation.width, value.translation.height) > 1 else {
            model.change { $0.curves[channel] = points }
            return
        }
        let low = i == 0 ? 0 : points[i - 1].x + 0.02, high = i == points.count - 1 ? 1 : points[i + 1].x - 0.02
        points[i] = CurvePoint(min(max(target.x, low), max(high, low)), min(max(target.y, 0), 1))
        model.change { $0.curves[channel] = points }
    }
}
