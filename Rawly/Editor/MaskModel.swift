import RawlyEngine
import SwiftUI

enum MaskKind: String, CaseIterable, Identifiable {
    case subject, background, person, sky, object, brush, linear, radial, luminance, color
    var id: String { rawValue }

    static let found: [MaskKind] = [.subject, .background, .sky, .person, .object]
    static let drawn: [MaskKind] = [.brush, .linear, .radial]
    static let ranges: [MaskKind] = [.luminance, .color]

    var title: LocalizedStringResource {
        switch self {
        case .subject: "Subject"
        case .background: "Background"
        case .person: "People"
        case .sky: "Sky"
        case .object: "Tapped Object"
        case .brush: "Brush"
        case .linear: "Linear Gradient"
        case .radial: "Radial Gradient"
        case .luminance: "Brightness Range"
        case .color: "Color Range"
        }
    }

    var symbol: String {
        switch self {
        case .subject: "person.and.background.dotted"
        case .background: "photo"
        case .person: "person.2"
        case .sky: "cloud.sun"
        case .object: "hand.tap"
        case .brush: "paintbrush.pointed"
        case .linear: "square.tophalf.filled"
        case .radial: "circle.circle"
        case .luminance: "sun.max"
        case .color: "eyedropper"
        }
    }
}

extension MaskPart {
    var kind: MaskKind {
        switch shape {
        case .linear: .linear
        case .radial: .radial
        case .brush: .brush
        case .luminance: .luminance
        case .color: .color
        case .area(let area, _, _):
            switch area { case .subject: isInverted ? .background : .subject; case .person: .person; case .object: .object; case .sky: .sky }
        }
    }
}

extension Mask {
    var title: Text { name.isEmpty ? Text(parts.first?.kind.title ?? "Mask") : Text(verbatim: name) }
    var symbol: String { parts.first?.kind.symbol ?? "circle.dashed" }
}

/// What the mask tool is doing right now. None of it is stored with the photo.
struct MaskSession {
    struct Pick: Equatable { let kind: MaskKind; let mask: String?; let mode: MaskPart.Mode }

    var mask: String?
    var part: String?
    /// Shows the selected area in red.
    var showsOverlay = false
    /// The next tap on the photo chooses a color or an object.
    var pick: Pick?
    var isSearching = false
    /// 1...100, relative to the visible photo: zooming in paints finer.
    var brushSize = 30.0
    var brushSoftness = 60.0
    var brushStrength = 100.0
    var isErasing = false
    var showsBrushSize = false
    /// The edit before the running stroke, to take it back when a second finger starts a zoom.
    var strokeStart: Recipe?
    var lastPoint: CGPoint?
}

extension EditorModel {
    var selectedMask: Mask? { tool == .masks ? recipe.masks.first { $0.id == masking.mask } : nil }
    var selectedPart: MaskPart? { selectedMask.flatMap { mask in mask.parts.first { $0.id == masking.part } ?? mask.parts.first } }
    var isPainting: Bool { phase == .ready && masking.pick == nil && selectedPart?.kind == .brush }

    /// Size of the brush on the photo, as a part of its longer edge.
    var brushRadius: Double { pow(masking.brushSize / 100, 1.6) * 0.2 / zoom }

    // MARK: Choosing and changing

    func selectMask(_ id: String?) {
        masking.mask = id
        masking.part = recipe.masks.first { $0.id == id }?.parts.first?.id
        masking.pick = nil
        masking.showsOverlay = id != nil && recipe.masks.first { $0.id == id }?.values.isEmpty == true
    }

    func changeMask(_ id: String? = nil, _ edit: (inout Mask) -> Void) {
        guard let i = recipe.masks.firstIndex(where: { $0.id == id ?? masking.mask }) else { return }
        change { edit(&$0.masks[i]) }
    }

    func applyMask(_ id: String? = nil, _ edit: (inout Mask) -> Void) { changeMask(id, edit); endChange() }

    func changePart(_ edit: (inout MaskPart) -> Void) {
        guard let id = selectedPart?.id else { return }
        changeMask { mask in if let i = mask.parts.firstIndex(where: { $0.id == id }) { edit(&mask.parts[i]) } }
    }

    func applyPart(_ edit: (inout MaskPart) -> Void) { changePart(edit); endChange() }

    func maskValue(_ adjustment: Adjustment) -> Binding<Double> {
        Binding { self.selectedMask?[adjustment] ?? 0 } set: { value in
            self.masking.showsOverlay = false
            self.changeMask { $0[adjustment] = value }
        }
    }

    func removeMask(_ id: String) {
        apply { $0.masks.removeAll { $0.id == id } }
        if masking.mask == id { selectMask(recipe.masks.last?.id) }
    }

    func duplicateMask(_ mask: Mask) {
        var copy = Mask(parts: mask.parts)
        (copy.name, copy.isInverted) = (mask.name, mask.isInverted)
        for adjustment in Mask.adjustments { copy[adjustment] = mask[adjustment] }
        apply { $0.masks.append(copy) }
        selectMask(copy.id)
    }

    func removePart(_ id: String) {
        guard let mask = selectedMask else { return }
        if mask.parts.count == 1 { removeMask(mask.id); return }
        applyMask { mask in
            mask.parts.removeAll { $0.id == id }
            // The first part always starts the mask.
            mask.parts[0].mode = .add
        }
        masking.part = selectedMask?.parts.last?.id
    }

    // MARK: Adding

    /// Without `mask` this starts a new mask, otherwise it adds a part to one.
    func addMask(_ kind: MaskKind, to mask: String? = nil, mode: MaskPart.Mode = .add) {
        masking.pick = nil
        let plan = sourcePlan
        func visible(_ x: Double, _ y: Double) -> CGPoint { plan.map { point(inPhoto: CGPoint(x: x, y: y), $0) } ?? CGPoint(x: x, y: y) }
        let size = 0.25 * max(recipe.geometry.crop.width, recipe.geometry.crop.height)
        switch kind {
        case .brush: masking.isErasing = false; insert(MaskPart(mode: mode, shape: .brush(strokes: [])), into: mask)
        case .linear: insert(MaskPart(mode: mode, shape: .linear(from: visible(0.5, 0.9), to: visible(0.5, 0.45))), into: mask)
        case .radial: insert(MaskPart(mode: mode, shape: .radial(center: visible(0.5, 0.5), width: size, height: size, angle: 0)), into: mask)
        case .luminance: insert(MaskPart(mode: mode, shape: .luminance(low: 0.6, high: 1)), into: mask)
        case .color, .object: masking.pick = .init(kind: kind, mask: mask, mode: mode)
        case .subject, .background: find(.subject, isInverted: kind == .background, mask: mask, mode: mode)
        case .person: find(.person, mask: mask, mode: mode)
        case .sky: find(.sky, mask: mask, mode: mode)
        }
    }

    private func insert(_ part: MaskPart, into id: String?) {
        if let id, recipe.masks.contains(where: { $0.id == id }) {
            applyMask(id) { $0.parts.append(part) }
            masking.mask = id
        } else {
            let mask = Mask(parts: [part])
            apply { $0.masks.append(mask) }
            masking.mask = mask.id
        }
        masking.part = part.id
        masking.showsOverlay = true
    }

    private func find(_ area: MaskShape.Area, at point: CGPoint? = nil, isInverted: Bool = false, mask: String?, mode: MaskPart.Mode) {
        guard let base = previewBase, !masking.isSearching else { return }
        masking.isSearching = true
        let engine = RenderEngine.shared
        Task {
            defer { masking.isSearching = false }
            do {
                let shape = try await Task.detached(priority: .userInitiated) { try await AreaFinder.find(area, at: point, in: base, engine: engine) }.value
                guard phase == .ready, tool == .masks else { return }
                insert(MaskPart(mode: mode, isInverted: isInverted, shape: shape), into: mask)
            } catch AreaFinder.Failure.nothingFound {
                switch area {
                case .subject: notice = "No subject found in this photo."
                case .person: notice = "No people found in this photo."
                case .sky: notice = "No sky found in this photo."
                case .object: notice = "No object found here. Tap another spot."
                }
            } catch {
                if area == .object || area == .sky { notice = "This selection is not available right now. Masks for the sky and for tapped objects need the internet once, to load Apple's model." }
                else { notice = "This selection is not available on this device." }
            }
        }
    }

    /// A tap on the photo while a color or an object is wanted. From 0 to 1 in the visible photo.
    func pickForMask(at point: CGPoint) {
        guard let pick = masking.pick, let plan = sourcePlan, let base = previewBase else { return }
        masking.pick = nil
        let place = self.point(inPhoto: point, plan)
        if pick.kind == .object { find(.object, at: place, mask: pick.mask, mode: pick.mode); return }
        let size = base.image.extent.size
        let color = RenderEngine.shared.averageColor(base, at: CGPoint(x: place.x * size.width, y: place.y * size.height))
        insert(MaskPart(mode: pick.mode, shape: .color(like: color)), into: pick.mask)
    }

    // MARK: Positions

    private var sourcePlan: GeometryPlan? { previewBase.map { GeometryPlan(recipe.geometry, source: $0.image.extent.size) } }

    /// 0...1 in the visible photo to 0...1 in the photo before the crop. Both start at the bottom left.
    private func point(inPhoto p: CGPoint, _ plan: GeometryPlan) -> CGPoint {
        guard let size = previewBase?.image.extent.size else { return p }
        let q = plan.sourcePoint(forResult: CGPoint(x: p.x * plan.crop.width, y: p.y * plan.crop.height))
        return CGPoint(x: q.x / size.width, y: q.y / size.height)
    }

    /// `rect` is the visible photo on the canvas.
    func maskPoint(at location: CGPoint, in rect: CGRect) -> CGPoint {
        guard let plan = sourcePlan, rect.width > 0 else { return .zero }
        return point(inPhoto: CGPoint(x: (location.x - rect.minX) / rect.width, y: 1 - (location.y - rect.minY) / rect.height), plan)
    }

    func canvasPoint(_ p: CGPoint, in rect: CGRect) -> CGPoint {
        guard let plan = sourcePlan, let size = previewBase?.image.extent.size else { return .zero }
        let q = plan.resultPoint(forSource: CGPoint(x: p.x * size.width, y: p.y * size.height))
        return CGPoint(x: rect.minX + q.x / plan.crop.width * rect.width, y: rect.maxY - q.y / plan.crop.height * rect.height)
    }

    /// Width and height of the photo before the crop, the longer edge is 1.
    var photoShape: CGSize {
        guard let size = previewBase?.image.extent.size else { return CGSize(width: 1, height: 1) }
        let long = max(size.width, size.height)
        return CGSize(width: size.width / long, height: size.height / long)
    }

    // MARK: Painting

    func paint(at location: CGPoint, in rect: CGRect, pressure: Double = 1) {
        guard isPainting, case .brush(var strokes)? = selectedPart?.shape else { return }
        let point = maskPoint(at: location, in: rect)
        if masking.strokeStart == nil {
            masking.strokeStart = recipe
            masking.showsOverlay = true
            strokes.append(BrushStroke(radius: brushRadius, hardness: 1 - masking.brushSoftness / 100, strength: masking.brushStrength / 100, isErasing: masking.isErasing))
        } else if let last = masking.lastPoint, hypot((point.x - last.x) * photoShape.width, (point.y - last.y) * photoShape.height) < brushRadius * 0.12 {
            // Closer points add nothing but size.
            return
        }
        masking.lastPoint = point
        strokes[strokes.count - 1].add(point, pressure: pressure)
        changePart { $0.shape = .brush(strokes: strokes) }
    }

    func endStroke() {
        guard masking.strokeStart != nil else { return }
        (masking.strokeStart, masking.lastPoint) = (nil, nil)
        endChange()
    }

    func cancelStroke() {
        guard let start = masking.strokeStart else { return }
        change { $0 = start }
        endStroke()
    }

    /// Areas are found again, because they belong to the other photo.
    func pasteWithMasks(_ copied: Recipe) {
        guard let base = previewBase else { return }
        let engine = RenderEngine.shared
        Task {
            var next = copied
            next.masks = await Task.detached { await AreaFinder.refresh(copied.masks, in: base, engine: engine) }.value
            if next.masks.count < copied.masks.count { notice = "Some masks do not fit this photo and were left out." }
            paste(next, sections: RecipeSection.look.union([.masks]))
        }
    }
}
