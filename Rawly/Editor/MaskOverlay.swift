import RawlyEngine
import SwiftUI

/// Handles for gradients, the size of the brush, and hints.
struct MaskOverlay: View {
    let model: EditorModel
    let padding: EdgeInsets
    @State private var hover: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let rect = CanvasLayout.rect(content: model.displaySize, in: proxy.size, padding: padding, zoom: model.zoom, offset: model.offset)
            ZStack {
                switch model.selectedPart?.shape {
                case .linear(let from, let to): linear(from, to, rect)
                case .radial(let center, let width, let height, let angle): radial(center, width, height, angle, rect)
                default: EmptyView()
                }
                if model.isPainting, let center = model.masking.showsBrushSize ? CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2) : hover {
                    let radius = model.brushRadius * max(rect.width / (model.photoShape.width * model.recipe.geometry.crop.width), 1)
                    Circle().stroke(.white, lineWidth: 1.5).shadow(radius: 1).frame(width: radius * 2, height: radius * 2).position(center).allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(.named("mask"))
            #if os(macOS)
            .onContinuousHover { phase in if case .active(let point) = phase { hover = point } else { hover = nil } }
            #endif
            .overlay(alignment: .top) { hint.padding(padding).padding(.top, 8) }
        }
    }

    @ViewBuilder private var hint: some View {
        if model.masking.isSearching {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Searching…") }.modifier(HintStyle())
        } else if let pick = model.masking.pick {
            Text(pick.kind == .color ? "Tap a color in the photo" : "Tap an object in the photo").modifier(HintStyle())
        }
    }

    private struct HintStyle: ViewModifier {
        func body(content: Content) -> some View { content.font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6).glassEffect() }
    }

    // MARK: Linear

    @ViewBuilder private func linear(_ from: CGPoint, _ to: CGPoint, _ rect: CGRect) -> some View {
        let a = model.canvasPoint(from, in: rect), b = model.canvasPoint(to, in: rect)
        let length = max(hypot(b.x - a.x, b.y - a.y), 1), nx = -(b.y - a.y) / length * 2000, ny = (b.x - a.x) / length * 2000
        Path { path in
            for p in [a, b] { path.move(to: CGPoint(x: p.x - nx, y: p.y - ny)); path.addLine(to: CGPoint(x: p.x + nx, y: p.y + ny)) }
            path.move(to: a); path.addLine(to: b)
        }
        .stroke(.white.opacity(0.8), lineWidth: 1).shadow(radius: 1).allowsHitTesting(false)
        handle("Start of the gradient", at: a) { p in model.changePart { $0.shape = .linear(from: model.maskPoint(at: p, in: rect), to: to) } }
        handle("End of the gradient", at: b) { p in model.changePart { $0.shape = .linear(from: from, to: model.maskPoint(at: p, in: rect)) } }
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        handle("Move Mask", at: middle, isMain: true) { p in
            let m = model.maskPoint(at: p, in: rect), dx = m.x - (from.x + to.x) / 2, dy = m.y - (from.y + to.y) / 2
            model.changePart { $0.shape = .linear(from: CGPoint(x: from.x + dx, y: from.y + dy), to: CGPoint(x: to.x + dx, y: to.y + dy)) }
        }
    }

    // MARK: Radial

    @ViewBuilder private func radial(_ center: CGPoint, _ width: Double, _ height: Double, _ angle: Double, _ rect: CGRect) -> some View {
        let shape = model.photoShape, turn = angle * .pi / 180
        // Every point goes through the crop, so the ellipse also fits a photo with perspective.
        let place = { (x: Double, y: Double) in
            model.canvasPoint(CGPoint(x: center.x + (x * cos(turn) - y * sin(turn)) / shape.width, y: center.y + (x * sin(turn) + y * cos(turn)) / shape.height), in: rect)
        }
        Path { path in
            for i in 0...72 {
                let t = Double(i) / 72 * 2 * .pi, p = place(width * cos(t), height * sin(t))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
        .stroke(.white.opacity(0.8), lineWidth: 1).shadow(radius: 1).allowsHitTesting(false)
        let offset = { (p: CGPoint) in
            let m = model.maskPoint(at: p, in: rect)
            return CGPoint(x: (m.x - center.x) * shape.width, y: (m.y - center.y) * shape.height)
        }
        // The side handle also turns the ellipse.
        handle("Width and Rotation", at: place(width, 0)) { p in
            let d = offset(p)
            model.changePart { $0.shape = .radial(center: center, width: max(hypot(d.x, d.y), 0.01), height: height, angle: atan2(d.y, d.x) * 180 / .pi) }
        }
        handle("Height", at: place(0, height)) { p in
            let d = offset(p)
            model.changePart { $0.shape = .radial(center: center, width: width, height: max(abs(d.y * cos(turn) - d.x * sin(turn)), 0.01), angle: angle) }
        }
        handle("Move Mask", at: place(0, 0), isMain: true) { p in
            let m = model.maskPoint(at: p, in: rect)
            model.changePart { $0.shape = .radial(center: m, width: width, height: height, angle: angle) }
        }
    }

    private func handle(_ title: LocalizedStringKey, at point: CGPoint, isMain: Bool = false, move: @escaping (CGPoint) -> Void) -> some View {
        Circle().fill(isMain ? Color.accentColor : .white).frame(width: isMain ? 16 : 13, height: isMain ? 16 : 13).shadow(radius: 2)
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("mask")).onChanged { model.masking.showsOverlay = true; move($0.location) }.onEnded { _ in model.endChange() })
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAction(named: "Move Left") { move(CGPoint(x: point.x - 12, y: point.y)); model.endChange() }
            .accessibilityAction(named: "Move Right") { move(CGPoint(x: point.x + 12, y: point.y)); model.endChange() }
            .accessibilityAction(named: "Move Up") { move(CGPoint(x: point.x, y: point.y - 12)); model.endChange() }
            .accessibilityAction(named: "Move Down") { move(CGPoint(x: point.x, y: point.y + 12)); model.endChange() }
            .position(point)
    }
}

#if !os(macOS)
/// Takes strokes from finger and Pencil. SwiftUI gestures do not report the pressure.
struct BrushSurface: UIViewRepresentable {
    let onPaint: (CGPoint, Double) -> Void
    let onEnd: () -> Void
    let onCancel: () -> Void
    let onPan: (CGSize) -> Void
    let onMagnify: (CGFloat) -> Void

    func makeUIView(context: Context) -> Surface { Surface() }
    func updateUIView(_ view: Surface, context: Context) { view.actions = self }

    final class Surface: UIView, UIGestureRecognizerDelegate {
        var actions: BrushSurface?
        private var active: UITouch?

        init() {
            super.init(frame: .zero)
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            pan.minimumNumberOfTouches = 2
            for recognizer in [pinch, pan] as [UIGestureRecognizer] {
                recognizer.delegate = self
                recognizer.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
                addGestureRecognizer(recognizer)
            }
            isMultipleTouchEnabled = true
        }
        required init?(coder: NSCoder) { fatalError("Not used") }

        func gestureRecognizer(_ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { other.view === self }

        @objc private func pinch(_ sender: UIPinchGestureRecognizer) { actions?.onMagnify(sender.scale); sender.scale = 1 }
        @objc private func pan(_ sender: UIPanGestureRecognizer) {
            let t = sender.translation(in: self)
            actions?.onPan(CGSize(width: t.x, height: t.y))
            sender.setTranslation(.zero, in: self)
        }

        private func paint(_ touch: UITouch, _ event: UIEvent?) {
            for t in event?.coalescedTouches(for: touch) ?? [touch] {
                // A normal line on paper is about a quarter of the possible force.
                let pressure = t.type == .pencil && t.maximumPossibleForce > 0 ? min(t.force / t.maximumPossibleForce * 3, 1) : 1
                actions?.onPaint(t.preciseLocation(in: self), pressure)
            }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard active == nil, let touch = touches.first else { return }
            if touch.type == .direct, UIPencilInteraction.prefersPencilOnlyDrawing { return }
            active = touch
            paint(touch, event)
        }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { if let active, touches.contains(active) { paint(active, event) } }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { if let active, touches.contains(active) { self.active = nil; actions?.onEnd() } }
        // A second finger starts zooming: the short line before it was not meant.
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { if let active, touches.contains(active) { self.active = nil; actions?.onCancel() } }
    }
}
#endif
