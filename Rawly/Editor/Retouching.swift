import RawlyEngine
import SwiftUI

/// What the retouch tool is doing right now. None of it is stored with the photo.
struct RetouchSession {
    var mode = RetouchSpot.Mode.heal
    var spot: String?
    /// 1...100, relative to the visible photo: zooming in paints finer.
    var size = 25.0
    var softness = 30.0
    var showsSize = false
    /// The stroke being painted. It becomes a spot when the finger lifts.
    var stroke: BrushStroke?
    var isSearching = false
    var showsBackground = false
    var showsPortrait = false
    var showsSky = false
}

extension RetouchSpot.Mode {
    var title: LocalizedStringResource { switch self { case .heal: "Heal"; case .clone: "Clone"; case .remove: "Remove" } }
    var symbol: String { switch self { case .heal: "bandage"; case .clone: "square.on.square"; case .remove: "eraser" }
    }
    /// In the order of the picker.
    static let tools: [Self] = [.heal, .clone]
    var canChange: Bool { self != .remove }
}

extension EditorModel {
    var selectedSpot: RetouchSpot? { tool == .retouch ? recipe.retouch.first { $0.id == retouching.spot } : nil }
    var isRetouching: Bool { phase == .ready && tool == .retouch && !retouching.isSearching && !(retouching.showsBackground && recipe.background != nil) && !(retouching.showsPortrait && recipe.portrait != nil) && !(retouching.showsSky && recipe.sky != nil) }
    var retouchRadius: Double { pow(retouching.size / 100, 1.6) * 0.15 / zoom }

    func paintSpot(at location: CGPoint, in rect: CGRect, pressure: Double = 1) {
        guard isRetouching else { return }
        let point = maskPoint(at: location, in: rect)
        if retouching.stroke == nil { retouching.stroke = BrushStroke(radius: retouchRadius, hardness: 1 - retouching.softness / 100) }
        if let last = retouching.stroke?.lastPoint, hypot((point.x - last.x) * photoShape.width, (point.y - last.y) * photoShape.height) < retouchRadius * 0.15 { return }
        retouching.stroke?.add(point, pressure: pressure)
    }

    func cancelSpot() { retouching.stroke = nil }

    func endSpot() {
        guard let stroke = retouching.stroke, let base = previewBase else { return }
        search(stroke, mode: retouching.mode, in: base) { offset in
            let spot = RetouchSpot(mode: self.retouching.mode, stroke: stroke, offset: offset)
            self.apply { $0.retouch.append(spot) }
            self.retouching.spot = spot.id
        }
    }

    private func search(_ stroke: BrushStroke, mode: RetouchSpot.Mode, in base: BaseImage, done: @escaping (CGPoint) -> Void) {
        guard !retouching.isSearching else { return }
        retouching.isSearching = true
        let engine = RenderEngine.shared
        Task {
            let offset = await Task.detached(priority: .userInitiated) { Retoucher.findSource(for: stroke, mode: mode, in: base, engine: engine) }.value
            retouching.isSearching = false
            retouching.stroke = nil
            guard phase == .ready, tool == .retouch else { return }
            if let offset { done(offset) } else { notice = "No matching area found. Paint a smaller spot." }
        }
    }

    func changeSpot(_ edit: (inout RetouchSpot) -> Void) {
        guard let i = recipe.retouch.firstIndex(where: { $0.id == retouching.spot }) else { return }
        change { edit(&$0.retouch[i]) }
    }

    /// Finds the source again, for example after the mode changed.
    func searchSourceAgain() {
        guard let spot = selectedSpot, let i = recipe.retouch.firstIndex(of: spot), let base = base(with: Array(recipe.retouch[..<i])) else { return }
        search(spot.stroke, mode: spot.mode, in: base) { offset in self.changeSpot { $0.offset = offset }; self.endChange() }
    }

    func removeSpot(_ id: String) {
        apply { $0.retouch.removeAll { $0.id == id } }
        retouching.spot = nil
    }
}

extension BrushStroke {
    var lastPoint: CGPoint? { points.count >= 3 ? CGPoint(x: points[points.count - 3], y: points[points.count - 2]) : nil }
}

/// Settings of the brush, or of the selected spot.
struct RetouchPanel: View {
    @Bindable var model: EditorModel
    let isCompact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 14) {
            if model.retouching.showsBackground, model.recipe.background != nil { BackgroundPanel(model: model) }
            else if model.retouching.showsSky, model.recipe.sky != nil { SkyPanel(model: model, isCompact: isCompact) }
            else if model.retouching.showsPortrait, model.recipe.portrait != nil { PortraitPanel(model: model) } else { tools }
        }
        .padding(.horizontal, isCompact ? 24 : 0)
    }

    @ViewBuilder private var tools: some View {
            if model.selectedSpot?.mode != .remove { Picker("Mode", selection: Binding { model.selectedSpot?.mode ?? model.retouching.mode } set: { mode in
                model.retouching.mode = mode
                if model.selectedSpot != nil { model.changeSpot { $0.mode = mode }; model.endChange() }
            }) {
                ForEach(RetouchSpot.Mode.tools, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().disabled(model.retouching.isSearching) }
            if let spot = model.selectedSpot {
                HStack {
                    if spot.mode == .remove { Label("Removed", systemImage: "eraser").foregroundStyle(.secondary) }
                    else { Button("Find New Source", systemImage: "arrow.trianglehead.2.clockwise.rotate.90") { model.searchSourceAgain() } }
                    Spacer()
                    Button("Delete", systemImage: "trash") { model.removeSpot(spot.id) }.labelStyle(.iconOnly)
                    Button("Done") { model.retouching.spot = nil }
                }
                .buttonStyle(.borderless).frame(minHeight: 32)
                SliderRow(value: Binding { spot.opacity } set: { value in model.changeSpot { $0.opacity = value } }, range: 0...100, title: Text("Opacity"), valueLabel: spot.opacity.rounded().formatted(), step: 5, resetValue: 100) { model.endChange() }
            } else {
                if model.retouching.isSearching {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Searching…") }.font(.footnote).foregroundStyle(.secondary).frame(minHeight: 32)
                } else {
                    let background = Button("Background", systemImage: "person.and.background.dotted") { model.openBackground() }.buttonStyle(.glass)
                        .accessibilityLabel(Text("Remove Background"))
                    let sky = Button("New Sky", systemImage: "cloud.sun") { model.openSky() }.buttonStyle(.glass)
                    let portrait = Button("Improve Faces", systemImage: "face.smiling") { model.openPortrait() }.buttonStyle(.glass)
                    // Apps cannot use Clean Up themselves, so this only tells where it is.
                    Text("Paint over small spots. To remove people or objects, use Clean Up in the Photos app or another app, then go on in Rawly.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if isCompact { ScrollView(.horizontal) { HStack { portrait; background; sky } }.scrollIndicators(.hidden).scrollClipDisabled() } else { portrait; background; sky }
                }
                row("Size", $model.retouching.size, reset: 25)
                row("Softness", $model.retouching.softness, reset: 30)
            }
    }

    private func row(_ title: LocalizedStringKey, _ value: Binding<Double>, reset: Double) -> some View {
        SliderRow(value: Binding { value.wrappedValue } set: { value.wrappedValue = $0; model.retouching.showsSize = true }, range: 1...100, title: Text(title), valueLabel: value.wrappedValue.rounded().formatted(), step: 5, resetValue: reset) {
            model.retouching.showsSize = false
        }
    }
}

/// Points for all spots, the outline of the selected one and its source.
struct RetouchOverlay: View {
    let model: EditorModel
    let padding: EdgeInsets
    @State private var hover: CGPoint?

    var body: some View {
        GeometryReader { proxy in
            let rect = CanvasLayout.rect(content: model.displaySize, in: proxy.size, padding: padding, zoom: model.zoom, offset: model.offset)
            let unit = rect.width / (model.photoShape.width * model.recipe.geometry.crop.width)
            ZStack {
                if let stroke = model.retouching.stroke {
                    line(stroke, shift: .zero, rect).stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: stroke.radius * unit * 2, lineCap: .round, lineJoin: .round)).allowsHitTesting(false)
                }
                ForEach(model.recipe.retouch) { spot in
                    if spot.id != model.retouching.spot {
                        Button { model.retouching.spot = spot.id } label: {
                            Circle().fill(.white).frame(width: 9, height: 9).shadow(radius: 2).frame(width: 28, height: 28).contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(spot.mode.title))
                        .position(model.canvasPoint(spot.center, in: rect))
                    }
                }
                if let spot = model.selectedSpot, spot.mode != .remove { selected(spot, unit, rect) }
                if let center = model.retouching.showsSize ? CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2) : model.selectedSpot == nil ? hover : nil {
                    let radius = model.retouchRadius * unit
                    Circle().stroke(.white, lineWidth: 1.5).shadow(radius: 1).frame(width: radius * 2, height: radius * 2).position(center).allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(.named("retouch"))
            #if os(macOS)
            .onContinuousHover { phase in if case .active(let point) = phase { hover = point } else { hover = nil } }
            #endif
        }
    }

    private func line(_ stroke: BrushStroke, shift: CGPoint, _ rect: CGRect) -> Path {
        Path { path in
            for i in stride(from: 0, to: stroke.points.count, by: 3) {
                let p = model.canvasPoint(CGPoint(x: stroke.points[i] + shift.x, y: stroke.points[i + 1] + shift.y), in: rect)
                if i == 0 { path.move(to: p); path.addLine(to: CGPoint(x: p.x + 0.01, y: p.y)) } else { path.addLine(to: p) }
            }
        }
    }

    @ViewBuilder private func selected(_ spot: RetouchSpot, _ unit: CGFloat, _ rect: CGRect) -> some View {
        let style = StrokeStyle(lineWidth: max(spot.stroke.radius * unit * 2, 1), lineCap: .round, lineJoin: .round)
        let source = CGPoint(x: spot.center.x + spot.offset.x, y: spot.center.y + spot.offset.y)
        let from = model.canvasPoint(source, in: rect), to = model.canvasPoint(spot.center, in: rect)
        Group {
            line(spot.stroke, shift: .zero, rect).strokedPath(style).stroke(.white, lineWidth: 1.5)
            line(spot.stroke, shift: spot.offset, rect).strokedPath(style).stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            Path { $0.move(to: from); $0.addLine(to: to) }.stroke(.white.opacity(0.7), lineWidth: 1)
        }
        .shadow(radius: 1).allowsHitTesting(false)
        let move = { (p: CGPoint) in
            let m = model.maskPoint(at: p, in: rect)
            model.changeSpot { $0.offset = CGPoint(x: min(max(m.x, 0), 1) - spot.center.x, y: min(max(m.y, 0), 1) - spot.center.y) }
        }
        Circle().fill(Color.accentColor).frame(width: 16, height: 16).shadow(radius: 2).frame(width: 44, height: 44).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("retouch")).onChanged { move($0.location) }.onEnded { _ in model.endChange() })
            .accessibilityElement()
            .accessibilityLabel("Source")
            .accessibilityAction(named: "Move Left") { move(CGPoint(x: from.x - 12, y: from.y)); model.endChange() }
            .accessibilityAction(named: "Move Right") { move(CGPoint(x: from.x + 12, y: from.y)); model.endChange() }
            .accessibilityAction(named: "Move Up") { move(CGPoint(x: from.x, y: from.y - 12)); model.endChange() }
            .accessibilityAction(named: "Move Down") { move(CGPoint(x: from.x, y: from.y + 12)); model.endChange() }
            .position(from)
    }
}
