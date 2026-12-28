import PhotosUI
import RawlyEngine
import SwiftUI

extension Layer {
    var title: LocalizedStringResource {
        switch content {
        case .picture: "Photo"
        case .text(let text): text.string.isEmpty ? "Text" : "\(String(text.string.prefix(14)))"
        case .shape(let shape): shape.kind.title
        }
    }
    /// Middle on the canvas, where y goes down.
    func center(in rect: CGRect) -> CGPoint { CGPoint(x: rect.minX + x * rect.width, y: rect.maxY - y * rect.height) }

    /// Small layers have a larger area, so they stay easy to touch.
    func contains(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard let size = bounds(in: rect.size) else { return false }
        let c = center(in: rect), a = -rotation * .pi / 180, dx = point.x - c.x, dy = point.y - c.y
        return abs(dx * cos(a) - dy * sin(a)) <= max(size.width / 2, 18) && abs(dx * sin(a) + dy * cos(a)) <= max(size.height / 2, 18)
    }

    var symbol: String { switch content { case .picture(let id): PictureStore.shared.contains(id) ? "photo" : "exclamationmark.triangle"; case .text: "textformat"; case .shape(let shape): shape.kind.symbol } }
}

extension Layer.Shape.Kind {
    var title: LocalizedStringResource { switch self { case .rectangle: "Rectangle"; case .ellipse: "Ellipse"; case .triangle: "Triangle"; case .star: "Star"; case .line: "Line"; case .arrow: "Arrow" } }
    var symbol: String { switch self { case .rectangle: "rectangle"; case .ellipse: "circle"; case .triangle: "triangle"; case .star: "star"; case .line: "line.diagonal"; case .arrow: "arrow.right" } }
}

extension Layer.Blend {
    var title: LocalizedStringResource {
        switch self {
        case .normal: "Normal"; case .multiply: "Multiply"; case .screen: "Screen"; case .overlay: "Overlay"; case .softLight: "Soft Light"
        case .darken: "Darken"; case .lighten: "Lighten"; case .color: "Color"; case .luminosity: "Luminosity"
        }
    }
}

extension Layer.Text.Font {
    var title: LocalizedStringResource {
        switch self { case .system: "Standard"; case .modern: "Modern"; case .geometric: "Geometric"; case .classic: "Classic"; case .elegant: "Elegant"; case .script: "Script"; case .typewriter: "Typewriter" }
    }
}

extension EditorModel {
    var layer: Layer? { recipe.layers.first { $0.id == selectedLayer } }

    /// The top layer under the finger. Another tap takes the next one below, then none.
    func selectLayer(at point: CGPoint, in rect: CGRect) {
        let hit = recipe.layers.reversed().filter { !$0.isHidden && $0.contains(point, in: rect) }
        if let i = hit.firstIndex(where: { $0.id == selectedLayer }) { selectedLayer = i + 1 < hit.count ? hit[i + 1].id : nil } else { selectedLayer = hit.first?.id }
    }

    func addLayer(_ content: Layer.Content) {
        if case .picture(let id) = content, !recipe.layerPictures.contains(id), recipe.layerPictures.count >= PictureStore.mostLayers {
            notice = "One photo can hold up to \(PictureStore.mostLayers) different pictures as layers."
            return
        }
        let layer = Layer(content)
        apply { $0.layers.append(layer) }
        selectedLayer = layer.id
    }

    /// For sliders and gestures: call `endChange` afterwards.
    func changeLayer(_ edit: (inout Layer) -> Void) {
        guard let id = selectedLayer else { return }
        change { recipe in if let i = recipe.layers.firstIndex(where: { $0.id == id }) { edit(&recipe.layers[i]) } }
    }

    func setLayer(_ edit: (inout Layer) -> Void) { changeLayer(edit); endChange() }

    func removeLayer() {
        apply { recipe in
            recipe.layers.removeAll { $0.id == selectedLayer }
            if !recipe.layers.contains(where: \.isBehindSubject) { recipe.layerSubject = nil }
        }
        selectedLayer = recipe.layers.last?.id
    }

    func duplicateLayer() {
        guard let layer, let i = recipe.layers.firstIndex(of: layer) else { return }
        var copy = Layer(layer.content)
        (copy.blend, copy.opacity, copy.size, copy.rotation, copy.isBehindSubject) = (layer.blend, layer.opacity, layer.size, layer.rotation, layer.isBehindSubject)
        (copy.x, copy.y) = (min(layer.x + 0.04, 1), max(layer.y - 0.04, 0))
        apply { $0.layers.insert(copy, at: i + 1) }
        selectedLayer = copy.id
    }

    func moveLayer(by step: Int) {
        guard let layer, let i = recipe.layers.firstIndex(of: layer), recipe.layers.indices.contains(i + step) else { return }
        apply { $0.layers.swapAt(i, i + step) }
    }

    /// Finds the subject the first time.
    func setBehindSubject(_ isBehind: Bool) {
        guard isBehind, recipe.layerSubject == nil else { setLayer { $0.isBehindSubject = isBehind }; return }
        guard let base = previewBase, !isFindingSubject else { return }
        isFindingSubject = true
        let engine = RenderEngine.shared, id = selectedLayer
        Task {
            defer { isFindingSubject = false }
            do {
                let subject = try await Task.detached(priority: .userInitiated) { try await AreaFinder.find(.subject, in: base, engine: engine) }.value
                guard phase == .ready else { return }
                apply { recipe in
                    guard let i = recipe.layers.firstIndex(where: { $0.id == id }) else { return }
                    recipe.layerSubject = subject
                    recipe.layers[i].isBehindSubject = true
                }
            } catch AreaFinder.Failure.nothingFound { notice = "No subject found in this photo." } catch { notice = "This selection is not available on this device." }
        }
    }
}

struct LayerPanel: View {
    let model: EditorModel
    let isCompact: Bool
    @State private var picksPhoto = false
    @State private var picked: PhotosPickerItem?
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            list
            if let layer = model.layer {
                if isCompact { ScrollView { controls(layer) }.frame(height: 210).scrollBounceBehavior(.basedOnSize) } else { controls(layer) }
            } else if model.recipe.layers.isEmpty {
                Text("Add a photo, text or a shape on top of your photo.").font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, isCompact ? 24 : 0)
        .photosPicker(isPresented: $picksPhoto, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { if let id = await model.storePicture(item) { model.addLayer(.picture(id)) } }
        }
    }

    private var list: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu("Add Layer", systemImage: "plus") {
                    Button("Photo", systemImage: "photo") { picksPhoto = true }
                    Button("Text", systemImage: "textformat") { model.addLayer(.text(.init(string: String(localized: "Text")))) }
                    Menu("Shape", systemImage: "square.on.circle") {
                        ForEach(Layer.Shape.Kind.allCases, id: \.self) { kind in Button { model.addLayer(.shape(.init(kind: kind))) } label: { Label { Text(kind.title) } icon: { Image(systemName: kind.symbol) } } }
                    }
                }
                .menuIndicator(.hidden).labelStyle(.iconOnly).buttonStyle(.glass)
                // The top layer comes first.
                ForEach(model.recipe.layers.reversed()) { layer in
                    Button { model.selectedLayer = model.selectedLayer == layer.id ? nil : layer.id } label: {
                        Label { Text(layer.title).lineLimit(1) } icon: { Image(systemName: layer.isHidden ? "eye.slash" : layer.symbol) }
                            .font(.footnote).padding(.horizontal, 12).frame(minHeight: 34)
                            .background(Capsule().fill(model.selectedLayer == layer.id ? AnyShapeStyle(Color.accentColor.opacity(0.35)) : AnyShapeStyle(.quinary)))
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.selectedLayer == layer.id ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private func controls(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch layer.content {
            case .text(let text): textControls(text)
            case .shape(let shape): shapeControls(shape)
            case .picture: EmptyView()
            }
            row("Opacity", layer.opacity, 0...100, reset: 100) { $0.opacity = $1 }
            row("Size", layer.size * 100, isText(layer) ? 1...60 : 2...200, reset: isText(layer) ? 10 : 50) { $0.size = $1 / 100 }
            row("Rotation", layer.rotation, -180...180, reset: 0) { $0.rotation = $1 }
            HStack {
                Text("Blend Mode").font(.subheadline)
                Spacer()
                Picker("Blend Mode", selection: Binding { layer.blend } set: { mode in model.setLayer { $0.blend = mode } }) { ForEach(Layer.Blend.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .labelsHidden().pickerStyle(.menu)
            }
            .frame(minHeight: 32)
            Toggle(isOn: Binding { layer.isBehindSubject } set: { model.setBehindSubject($0) }) {
                HStack(spacing: 8) { Text("Behind the Subject").font(.subheadline); if model.isFindingSubject { ProgressView().controlSize(.small) } }
            }
            .disabled(model.isFindingSubject).frame(minHeight: 32)
            HStack(spacing: 18) {
                Button("Bring Forward", systemImage: "square.2.layers.3d.top.filled") { model.moveLayer(by: 1) }.disabled(model.recipe.layers.last?.id == layer.id)
                Button("Send Backward", systemImage: "square.2.layers.3d.bottom.filled") { model.moveLayer(by: -1) }.disabled(model.recipe.layers.first?.id == layer.id)
                Button(layer.isHidden ? "Show" : "Hide", systemImage: layer.isHidden ? "eye" : "eye.slash") { model.setLayer { $0.isHidden.toggle() } }
                Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateLayer() }
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) { model.removeLayer() }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3).frame(minHeight: 40)
        }
        // Room for the switches, which reach slightly beyond their frame.
        .padding(.trailing, 4)
    }

    private func isText(_ layer: Layer) -> Bool { if case .text = layer.content { true } else { false } }

    @ViewBuilder private func textControls(_ text: Layer.Text) -> some View {
        TextField("Text", text: Binding { text.string } set: { value in model.changeWithPause("text \(model.selectedLayer ?? "")") { changeText { $0.string = String(value.prefix(500)) } } }, axis: .vertical)
            .textFieldStyle(.roundedBorder).lineLimit(1...4)
            .focused($isTyping)
            .onSubmit { model.endChange() }
            .onChange(of: isTyping) { _, isTyping in if !isTyping { model.endPausedChange() } }
        HStack {
            Text("Font").font(.subheadline)
            Spacer()
            Picker("Font", selection: Binding { text.font } set: { font in changeText { $0.font = font }; model.endChange() }) { ForEach(Layer.Text.Font.allCases, id: \.self) { Text($0.title).tag($0) } }
                .labelsHidden().pickerStyle(.menu).fixedSize()
        }
        HStack {
            Picker("Alignment", selection: Binding { text.alignment } set: { value in changeText { $0.alignment = value }; model.endChange() }) {
                Label("Left", systemImage: "text.alignleft").tag(Layer.Text.Alignment.left); Label("Center", systemImage: "text.aligncenter").tag(Layer.Text.Alignment.center); Label("Right", systemImage: "text.alignright").tag(Layer.Text.Alignment.right)
            }
            .labelsHidden().labelStyle(.iconOnly).pickerStyle(.segmented).fixedSize()
            Spacer()
            ColorPicker("Color", selection: color(text.color) { value in changeText { $0.color = value } }, supportsOpacity: false).labelsHidden()
        }
        Toggle("Shadow", isOn: Binding { text.hasShadow } set: { value in changeText { $0.hasShadow = value }; model.endChange() }).font(.subheadline).frame(minHeight: 32)
    }

    @ViewBuilder private func shapeControls(_ shape: Layer.Shape) -> some View {
        ColorPicker("Color", selection: color(shape.color) { value in changeShape { $0.color = value } }, supportsOpacity: false).font(.subheadline).frame(minHeight: 32)
        Toggle("Outline Only", isOn: Binding { shape.isOutline } set: { value in changeShape { $0.isOutline = value }; model.endChange() }).font(.subheadline).frame(minHeight: 32)
        if shape.isOutline { row("Line Width", shape.line, 0...100, reset: 20) { layer, value in Self.edit(&layer) { $0.line = value } } }
        row("Height", shape.aspect * 100, 2...300, reset: Layer.Shape(kind: shape.kind).aspect * 100) { layer, value in Self.edit(&layer) { $0.aspect = value / 100 } }
    }

    private func changeText(_ edit: (inout Layer.Text) -> Void) { model.changeLayer { if case .text(var text) = $0.content { edit(&text); $0.content = .text(text) } } }
    private func changeShape(_ edit: (inout Layer.Shape) -> Void) { model.changeLayer { Self.edit(&$0, edit) } }
    private static func edit(_ layer: inout Layer, _ edit: (inout Layer.Shape) -> Void) { if case .shape(var shape) = layer.content { edit(&shape); layer.content = .shape(shape) } }

    private func color(_ color: Layer.Color, _ set: @escaping (Layer.Color) -> Void) -> Binding<Color> {
        Binding { Color(red: color.red, green: color.green, blue: color.blue) } set: { value in
            guard let parts = value.resolve(in: EnvironmentValues()).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .relativeColorimetric, options: nil)?.components, parts.count >= 3 else { return }
            model.changeWithPause("color \(model.selectedLayer ?? "")") { set(.init(red: min(max(parts[0], 0), 1), green: min(max(parts[1], 0), 1), blue: min(max(parts[2], 0), 1))) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Double, _ range: ClosedRange<Double>, reset: Double, _ set: @escaping (inout Layer, Double) -> Void) -> some View {
        SliderRow(value: Binding { value } set: { new in model.changeLayer { set(&$0, new) } }, range: range, title: Text(title), valueLabel: value.rounded().formatted(), step: 5, resetValue: reset) { model.endChange() }
    }
}

/// Frame around the selected layer: move with one finger, resize and turn with two, or with the handle in the corner.
/// Everything else goes on to the canvas: a tap selects a layer, and zooming works next to and on layers that are not selected.
struct LayerOverlay: View {
    let model: EditorModel
    let padding: EdgeInsets
    // Moving and resizing run at the same time, so each remembers its own start.
    @State private var moveStart: Layer?
    @State private var sizeStart: Layer?
    // These also end when the system takes the touches away.
    @GestureState private var isMoving = false
    @GestureState private var isSizing = false
    @GestureState private var isTurning = false
    @State private var guides: (x: Bool, y: Bool) = (false, false)

    var body: some View {
        GeometryReader { proxy in
            let rect = CanvasLayout.rect(content: model.displaySize, in: proxy.size, padding: padding, zoom: model.zoom, offset: model.offset)
            ZStack {
                if guides.x { Rectangle().fill(Color.accentColor).frame(width: 1, height: rect.height).position(x: rect.midX, y: rect.midY).allowsHitTesting(false) }
                if guides.y { Rectangle().fill(Color.accentColor).frame(width: rect.width, height: 1).position(x: rect.midX, y: rect.midY).allowsHitTesting(false) }
                ForEach(model.recipe.layers.filter { !$0.isHidden }) { layer in
                    if let size = layer.bounds(in: rect.size) { box(layer, size, rect) }
                }
                if let layer = model.layer, !layer.isHidden, let size = layer.bounds(in: rect.size) { handle(layer, size, rect) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(.named("layers"))
        }
        .onChange(of: isMoving) { _, isOn in if !isOn { moveStart = nil; guides = (false, false); finish() } }
        .onChange(of: isSizing || isTurning) { _, isOn in if !isOn { sizeStart = nil; finish() } }
        .onDisappear { if moveStart != nil || sizeStart != nil { model.endChange() } }
    }

    /// One step for the history when the last finger is gone.
    private func finish() { if moveStart == nil, sizeStart == nil { model.endChange() } }

    private func box(_ layer: Layer, _ size: CGSize, _ rect: CGRect) -> some View {
        let isSelected = model.selectedLayer == layer.id
        return Rectangle()
            .strokeBorder(isSelected ? Color.white : .clear, lineWidth: 1.5)
            .shadow(color: .black.opacity(isSelected ? 0.6 : 0), radius: 1)
            // Small layers stay easy to touch.
            .frame(width: size.width, height: size.height).padding(max((36 - min(size.width, size.height)) / 2, 0))
            .contentShape(.rect)
            .gesture(SpatialTapGesture(coordinateSpace: .named("layers")).onEnded { model.selectLayer(at: $0.location, in: rect) })
            .gesture(move(layer, rect))
            .simultaneousGesture(MagnifyGesture().simultaneously(with: RotateGesture()).updating($isSizing) { _, state, _ in state = true }.onChanged { value in
                let begin = sizeStart ?? layer
                sizeStart = begin
                model.changeLayer {
                    if let factor = value.first?.magnification { $0.size = min(max(begin.size * factor, 0.01), 4) }
                    if let turn = value.second?.rotation { $0.rotation = Self.snapped(begin.rotation + turn.degrees) }
                }
            })
            .rotationEffect(.degrees(layer.rotation))
            .position(layer.center(in: rect))
            .allowsHitTesting(isSelected)
            .accessibilityLabel(Text(layer.title)).accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selectedLayer = isSelected ? nil : layer.id }
    }

    private func move(_ layer: Layer, _ rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("layers")).updating($isMoving) { _, state, _ in state = true }.onChanged { value in
            let begin = moveStart ?? layer
            moveStart = begin
            var x = begin.x + value.translation.width / rect.width, y = begin.y - value.translation.height / rect.height
            // Holds on to the middle of the photo.
            let near = (x: abs(x - 0.5) * rect.width < 6, y: abs(y - 0.5) * rect.height < 6)
            if near.x { x = 0.5 }
            if near.y { y = 0.5 }
            guides = near
            model.changeLayer { $0.x = min(max(x, -0.2), 1.2); $0.y = min(max(y, -0.2), 1.2) }
        }
    }

    private func handle(_ layer: Layer, _ size: CGSize, _ rect: CGRect) -> some View {
        let middle = layer.center(in: rect), a = layer.rotation * .pi / 180, w = size.width / 2, h = size.height / 2
        return Image(systemName: "arrow.up.left.and.arrow.down.right").font(.caption2.bold()).foregroundStyle(.black)
            .frame(width: 24, height: 24).background(Circle().fill(.white)).shadow(radius: 2).frame(width: 44, height: 44).contentShape(.circle)
            .position(x: middle.x + w * cos(a) - h * sin(a), y: middle.y + w * sin(a) + h * cos(a))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("layers")).updating($isTurning) { _, state, _ in state = true }.onChanged { value in
                let begin = sizeStart ?? layer, from = CGPoint(x: value.startLocation.x - middle.x, y: value.startLocation.y - middle.y), to = CGPoint(x: value.location.x - middle.x, y: value.location.y - middle.y)
                sizeStart = begin
                let factor = hypot(to.x, to.y) / max(hypot(from.x, from.y), 1), turn = (atan2(to.y, to.x) - atan2(from.y, from.x)) * 180 / .pi
                model.changeLayer { $0.size = min(max(begin.size * factor, 0.01), 4); $0.rotation = Self.snapped(begin.rotation + turn) }
            })
            .accessibilityHidden(true)
    }

    /// Between -180 and 180, and exact at every eighth turn.
    static func snapped(_ degrees: Double) -> Double {
        var value = degrees.remainder(dividingBy: 360)
        let near = (value / 45).rounded() * 45
        if abs(value - near) < 2.5 { value = near }
        return value
    }
}
