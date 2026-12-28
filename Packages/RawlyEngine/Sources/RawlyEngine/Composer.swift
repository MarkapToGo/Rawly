import CoreImage
import Vision

/// The shape of a cinema crop. The names are the usual ones from film.
public enum CropFormat: String, CaseIterable, Sendable, Identifiable {
    /// Leaves the crop as it is.
    case keep
    case auto, scope, wide, hd, square, story
    public var id: String { rawValue }
    /// Width divided by height.
    public var ratio: Double? { switch self { case .keep, .auto: nil; case .scope: 2.39; case .wide: 1.85; case .hd: 16.0 / 9; case .square: 1; case .story: 9.0 / 16 } }
    /// The formats that look like a film.
    public static let cinema: [CropFormat] = [.keep, .auto, .scope, .wide, .hd]
}

/// Finds a crop that looks like a film frame: wide, level, with the subject at a strong place.
public enum Composer {
    /// What matters in the photo. All rectangles are parts of the level frame, origin at the top left.
    public struct Subject: Sendable, Equatable {
        public enum Kind: Sendable { case face, body, animal, thing }
        public var kind: Kind
        /// Must stay inside the crop.
        public var box: CGRect
        /// Where the eye goes: the eyes of a person, otherwise the middle.
        public var focus: CGPoint
        /// Stands against the sky, such as a tower. Then no suggestion may cut off its top.
        var top: Double?
        var keepsTop: Bool { top != nil }
        public init(kind: Kind, box: CGRect, focus: CGPoint) { self.kind = kind; self.box = box; self.focus = focus }
    }

    public struct Finding: Sendable {
        /// The best subject first. Later entries are smaller parts, used when the first does not fit.
        public var subjects: [Subject]
        public var straighten: Double
        /// Perspective that makes leaning buildings upright.
        public var vertical = 0.0
    }

    // MARK: Looking

    /// Without `levels` the angle stays as it is.
    public static func look(at base: BaseImage, geometry: Geometry, engine: RenderEngine, levels: Bool = true) async -> Finding {
        var level = geometry
        level.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        let isFree = levels && level.straighten == 0 && level.perspectiveVertical == 0 && level.perspectiveHorizontal == 0
        if isFree, let upright = UprightDetector.find(base, geometry: geometry, engine: engine), abs(upright.straighten) <= 5 {
            // A little of the lean stays: completely parallel walls look as if they fell forward.
            level.perspectiveVertical = min(max(upright.vertical * 0.85, -60), 60)
            level.straighten = upright.straighten
        } else if isFree, let angle = await HorizonDetector.straightenAngle(base, geometry: geometry, engine: engine), abs(angle) >= 0.3, abs(angle) <= 5 {
            // A larger angle is more likely a slope or a wish than a mistake.
            level.straighten = angle
        }
        var recipe = Recipe()
        recipe.geometry = level
        let image = Pipeline.render(base, recipe), factor = min(1024 / max(image.extent.width, image.extent.height), 1)
        let small = image.transformed(by: .init(scaleX: factor, y: factor))
        guard let cg = engine.context.createCGImage(small, from: small.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return Finding(subjects: [], straighten: level.straighten, vertical: level.perspectiveVertical) }
        var humans = DetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        async let faces = try? DetectFaceRectanglesRequest().perform(on: cg)
        async let bodies = try? humans.perform(on: cg)
        async let animals = try? RecognizeAnimalsRequest().perform(on: cg)
        async let attention = try? GenerateAttentionBasedSaliencyImageRequest().perform(on: cg)
        func flip(_ r: NormalizedRect) -> CGRect { let c = r.cgRect; return CGRect(x: c.minX, y: 1 - c.maxY, width: c.width, height: c.height) }
        let found = subjects(faces: (await faces ?? []).filter { $0.confidence > 0.5 }.map { flip($0.boundingBox) },
                             bodies: (await bodies ?? []).filter { $0.confidence > 0.5 }.map { flip($0.boundingBox) },
                             animals: (await animals ?? []).filter { $0.confidence > 0.5 }.map { flip($0.boundingBox) },
                             things: (await attention)?.salientObjects.map { flip($0.boundingBox) } ?? [])
        return Finding(subjects: whole(found, SkyFinder.Small(cg)), straighten: level.straighten, vertical: level.perspectiveVertical)
    }

    /// A part of the photo as it was taken, seen in the frame. Origin at the top left.
    static func place(_ box: CGRect, in base: BaseImage, geometry: Geometry) -> CGRect {
        var level = geometry
        level.crop = CGRect(x: 0, y: 0, width: 1, height: 1)
        let size = base.image.extent.size, plan = GeometryPlan(level, source: size)
        let corners = [(box.minX, box.minY), (box.maxX, box.minY), (box.minX, box.maxY), (box.maxX, box.maxY)].map { plan.map(CGPoint(x: $0.0 * size.width, y: $0.1 * size.height)) }
        let x = corners.map { $0.x / plan.frame.width }, y = corners.map { 1 - $0.y / plan.frame.height }
        return CGRect(x: x.min()!, y: y.min()!, width: x.max()! - x.min()!, height: y.max()! - y.min()!).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The point that belongs into the middle: a person or an animal, then what stands out clearly, then what draws attention.
    public static func focus(in base: BaseImage, geometry: Geometry, engine: RenderEngine) async -> CGPoint? {
        let first = await look(at: base, geometry: geometry, engine: engine, levels: false).subjects.first
        if let first, first.kind != .thing { return first.focus }
        if let outline = try? await AreaFinder.find(.subject, in: base, engine: engine), let box = AreaFinder.bounds(of: outline) {
            let place = place(box, in: base, geometry: geometry)
            // Passers-by in a corner and cars at the lower border are not the subject.
            let isBeside = place.maxY > 0.98 && (place.minX < 0.02 || place.maxX > 0.98) || place.midY > 0.85
            if !place.isNull, !isBeside, place.width * place.height < 0.8 { return CGPoint(x: place.midX, y: place.midY) }
        }
        return first?.focus
    }

    static func subjects(faces: [CGRect], bodies: [CGRect], animals: [CGRect], things: [CGRect]) -> [Subject] {
        func union(_ boxes: [CGRect]) -> CGRect? { boxes.isEmpty ? nil : boxes.dropFirst().reduce(boxes[0]) { $0.union($1) } }
        /// Small faces in the background do not decide the crop.
        func main(_ boxes: [CGRect]) -> [CGRect] {
            let largest = boxes.map(\.height).max() ?? 0
            return boxes.filter { $0.height > largest * 0.45 }
        }
        /// Without a face, people at the border of the photo and crowds are passers-by.
        func own(_ boxes: [CGRect]) -> [CGRect] {
            let inside = boxes.filter { $0.minX > 0.02 && $0.maxX < 0.98 }
            return inside.count > 4 ? [] : inside
        }
        var result: [Subject] = []
        let heads = main(faces.filter { $0.height > 0.025 })
            .map { CGRect(x: $0.minX - $0.width * 0.25, y: $0.minY - $0.height * 0.45, width: $0.width * 1.5, height: $0.height * 1.7) }
        if let head = union(heads) {
            let eyes = CGPoint(x: heads.map(\.midX).reduce(0, +) / Double(heads.count), y: heads.map { $0.minY + $0.height * 0.47 }.reduce(0, +) / Double(heads.count))
            let people = main(bodies)
            if let body = union(people)?.union(head) {
                result.append(Subject(kind: .face, box: body, focus: eyes))
                // From the head to the chest, the usual medium shot.
                result.append(Subject(kind: .face, box: CGRect(x: head.minX, y: head.minY, width: head.width, height: min(head.height * 1.9, body.maxY - head.minY)), focus: eyes))
            }
            result.append(Subject(kind: .face, box: head, focus: eyes))
        } else if let body = union(main(own(bodies))) {
            result.append(Subject(kind: .body, box: body, focus: CGPoint(x: body.midX, y: body.minY + body.height * 0.3)))
        } else if let animal = union(main(animals)) {
            result.append(Subject(kind: .animal, box: animal, focus: CGPoint(x: animal.midX, y: animal.minY + animal.height * 0.4)))
        } else if let thing = things.filter({ thing in
            // Attention also goes to passers-by at the border.
            !bodies.contains { body in
                let both = body.intersection(thing)
                return (body.minX <= 0.02 || body.maxX >= 0.98) && !both.isNull && both.width * both.height > 0.4 * thing.width * thing.height
            }
        }).max(by: { $0.width * $0.height < $1.width * $1.height }), thing.width * thing.height < 0.6 {
            result.append(Subject(kind: .thing, box: thing, focus: CGPoint(x: thing.midX, y: thing.midY)))
        }
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        return result.map { var s = $0; s.box = s.box.intersection(frame); return s }.filter { !$0.box.isNull && $0.box.width > 0 && $0.box.height > 0 }
    }

    /// Attention goes to the middle of a building. A crop must not cut off its towers, so a thing reaches up to the sky above it.
    /// If that gets too high for a wide crop, it loses its lower part instead.
    static func whole(_ subjects: [Subject], _ photo: SkyFinder.Small?) -> [Subject] {
        guard let photo else { return subjects }
        guard let first = subjects.first else { return tower(photo).map { [$0] } ?? [] }
        guard first.kind == .thing, let tops = skyline(photo, first.box), let highest = tops.filter({ $0 > 0 }).min() else { return subjects }
        // Attention likes bright clouds. With a building below them, the building is the subject.
        let real = tops.filter { $0 > 0 }.sorted(), roof = real[real.count / 2]
        if roof - first.box.minY > 0.25, roof < 0.59, first.box.maxY - roof < roof - first.box.minY {
            // What rises higher is a spire, unless there is sky again below it: then it is a cloud. Many high columns are clouds too.
            let left = max(Int(first.box.minX * Double(photo.width)), 0)
            let spires = tops.indices.filter { i in
                guard tops[i] > 0.05, tops[i] <= roof - 0.15 else { return false }
                let start = Int(tops[i] * Double(photo.height)), end = Int(roof * Double(photo.height)), sky = photo.colors[left + i]
                let bright = (start..<end).filter { y in let way = photo.colors[y * photo.width + left + i] - sky; return (way * way).sum() < 0.03 }
                return bright.count * 4 < end - start
            }.map { tops[$0] }
            let spire = spires.count * 4 < tops.count ? spires.min() : nil
            let top = max((spire ?? real.first { $0 > roof - 0.15 } ?? roof) - 0.025, 0)
            var subject = first
            subject.box = CGRect(x: first.box.minX, y: top, width: first.box.width, height: min(0.4, 1 - top))
            subject.focus = CGPoint(x: subject.box.midX, y: subject.box.midY)
            subject.top = top
            return [subject]
        }
        // Crosses and antennas are thinner than a pixel here.
        let top = max(highest - 0.025, 0)
        guard top < first.box.minY else {
            return subjects.map { var subject = $0; subject.top = top; return subject }
        }
        return [first.box.maxY - top, min(first.box.maxY - top, 0.62)].map { height in
            var subject = first
            subject.box = CGRect(x: first.box.minX, y: top, width: first.box.width, height: height)
            subject.focus.y = subject.box.midY
            subject.top = top
            return subject
        }
    }

    /// Something that rises far above everything else, when attention has found nothing.
    private static func tower(_ photo: SkyFinder.Small) -> Subject? {
        guard let tops = skyline(photo, CGRect(x: 0, y: 0, width: 1, height: 1)) else { return nil }
        // Walls at the border of the photo have no top.
        let real = tops.filter { $0 > 0 }.sorted()
        guard let highest = real.first, real[real.count / 2] - highest > 0.12 else { return nil }
        // Clouds and leaves end at the upper border, a tower with sky above it does not.
        guard highest > 0.05 else { return nil }
        // Next to a wall its rough edge looks like a tower.
        let columns = tops.indices.filter { i in tops[i] > 0 && tops[i] < highest + 0.15 && !tops[max(i - 4, 0)...min(i + 4, tops.count - 1)].contains(0) }
        guard let left = columns.first, let right = columns.last, right - left < tops.count * 3 / 5 else { return nil }
        let width = Double(tops.count), top = max(highest - 0.025, 0)
        var subject = Subject(kind: .thing, box: CGRect(x: Double(left) / width, y: top, width: Double(right - left + 1) / width, height: min(0.62, 1 - top)), focus: .zero)
        subject.focus = CGPoint(x: subject.box.midX, y: subject.box.midY)
        subject.top = top
        return subject
    }

    /// Where the calm sky ends, for each column of the box, 0...1 from the top. 0 where there is no sky, `nil` if that is almost everywhere.
    static func skyline(_ photo: SkyFinder.Small, _ box: CGRect) -> [Double]? {
        let left = max(Int(box.minX * Double(photo.width)), 0), right = min(Int(box.maxX * Double(photo.width)), photo.width - 1)
        guard right - left > 4 else { return nil }
        var tops: [Int] = []
        // What most of the upper border looks like is sky. A dark wall beside it is not.
        func middle(_ part: (SIMD3<Float>) -> Float) -> Float { photo.colors[..<photo.width].map(part).sorted()[photo.width / 2] }
        let usual = SIMD3(middle(\.x), middle(\.y), middle(\.z))
        for x in left...right {
            var sky = photo.colors[x]
            guard ((sky - usual) * (sky - usual)).sum() < 0.12 else { tops.append(0); continue }
            let end = min(Int(max(box.midY, 0.6) * Double(photo.height)), photo.height - 1)
            guard end > 1 else { return nil }
            // Clouds and the gradient of the sky change slowly, a roof does not.
            let row = (1...end).first { y in
                let color = photo.colors[y * photo.width + x], change = color - sky
                if (change * change).sum() > 0.03 { return true }
                sky += change * 0.25
                return false
            }
            tops.append(row ?? end)
        }
        // Branches at the border of the photo: there is no sky to keep.
        guard tops.filter({ $0 <= 2 }).count * 4 < tops.count else { return nil }
        return tops.map { $0 <= 2 ? 0 : Double($0) / Double(photo.height) }
    }

    /// Several frames of a video get one crop, so it has to fit all of them.
    public static func combined(_ findings: [Finding]) -> Finding {
        let seen = findings.filter { !$0.subjects.isEmpty }
        // People matter more than things, also when they are visible for a short time only.
        let people = seen.filter { $0.subjects[0].kind != .thing }, used = people.isEmpty ? seen : people
        guard let kind = used.first?.subjects[0].kind else { return Finding(subjects: [], straighten: 0) }
        func merge(_ parts: [Subject]) -> Subject {
            let box = parts.dropFirst().reduce(parts[0].box) { $0.union($1.box) }, count = Double(parts.count)
            return Subject(kind: kind, box: box, focus: CGPoint(x: parts.reduce(0) { $0 + $1.focus.x } / count, y: parts.reduce(0) { $0 + $1.focus.y } / count))
        }
        let whole = merge(used.map { $0.subjects[0] }), smallest = merge(used.compactMap(\.subjects.last))
        return Finding(subjects: whole == smallest ? [whole] : [whole, smallest], straighten: 0)
    }

    // MARK: Framing

    /// The best crop as a part of the frame, or `nil` when no crop keeps the subject.
    public static func crop(_ subjects: [Subject], frame: CGSize, format: CropFormat) -> CGRect? { crops(subjects, frame: frame, format: format).first }

    /// The best crop first, then other good ones: closer, and with the subject on the other side.
    public static func crops(_ subjects: [Subject], frame: CGSize, format: CropFormat) -> [CGRect] {
        guard frame.width > 0, frame.height > 0, format != .keep else { return [] }
        let shape = frame.width / frame.height
        let ratios: [Double] = if let ratio = format.ratio { [ratio] }
            // Upright photos stay upright: the shape of a film poster.
            else if shape < 1 { [2.0 / 3, 4.0 / 5] }
            // The widest format takes a lot away. People need more height.
            else if subjects.first.map({ $0.kind != .thing }) ?? false { [1.85, 16.0 / 9] } else { [2.39, 1.85, 16.0 / 9] }
        for subject in subjects {
            for ratio in ratios {
                let unit = ratio / shape
                guard let first = best(subject, unit) else { continue }
                let close = best(subject, unit, scales: [0.72, 0.62, 0.52]), left = best(subject, unit, scales: [0.88, 0.76], place: 1.0 / 3), right = best(subject, unit, scales: [0.88, 0.76], place: 2.0 / 3)
                var found = [first, close, left, right].compactMap(\.self)
                // A tower leaves little room to move, so other formats are the choice.
                if subject.keepsTop, format == .auto { found += ([1.5] + ratios).filter { $0 < ratio }.compactMap { best(subject, $0 / shape) } }
                // A large thing may lose its border, so there is always a choice.
                if subject.kind == .thing, distinct(found).count < 3 { found += others(unit, around: subject.focus).filter { shows(subject, $0) } }
                return Array(distinct(found).prefix(5))
            }
        }
        // A thing that is too large for the frame is seen as a surface: keep its middle. People and animals are never cut.
        if format == .auto, let first = subjects.first, first.kind != .thing { return [] }
        let unit = ratios[min(1, ratios.count - 1)] / shape, focus = subjects.last?.focus ?? CGPoint(x: 0.5, y: 0.45)
        // Taller formats show more of a building.
        let taller = format == .auto && shape > 1 ? [framed(1.5 / shape, 1, around: focus)] : []
        // Without a subject little is cut off: what fills the whole photo, such as a cathedral, is not found.
        if subjects.isEmpty, format == .auto, shape > 1 {
            // The format closest to the photo. A panorama stays as wide as it is.
            let closest = [1.5, 1.85, 2.39].first { shape <= $0 + 0.01 } ?? shape
            return distinct([framed(closest / shape, 1, around: focus), framed(unit, 1, around: focus)] + others(unit, around: focus))
        }
        return distinct([framed(unit, 1, around: focus)] + (others(unit, around: focus) + taller).filter { crop in subjects.first.map { shows($0, crop) } ?? true })
    }

    /// Half of what matters is the least, otherwise only empty sky is left. The tops of towers stay inside.
    private static func shows(_ subject: Subject, _ crop: CGRect) -> Bool {
        let seen = crop.intersection(subject.box)
        // What fits into the crop has to be in it, such as the head of a duck.
        if subject.box.width <= crop.width, subject.box.height <= crop.height, seen.width * seen.height < 0.93 * subject.box.width * subject.box.height { return false }
        guard !seen.isNull, seen.width * seen.height > 0.5 * min(subject.box.width * subject.box.height, crop.width * crop.height) else { return false }
        return subject.top.map { crop.minY <= $0 } ?? true
    }

    /// Closer, and moved to both ends of the direction in which there is room.
    private static func others(_ unit: Double, around focus: CGPoint) -> [CGRect] {
        [framed(unit, 0.75, around: focus)] + [0.0, 1.0].map { framed(unit, 1, around: unit > 1 ? CGPoint(x: focus.x, y: $0) : CGPoint(x: $0, y: focus.y)) }
    }

    /// Two crops that look nearly the same are no choice.
    private static func distinct(_ crops: [CGRect]) -> [CGRect] {
        var result: [CGRect] = []
        for crop in crops where !result.contains(where: { abs($0.midX - crop.midX) + abs($0.midY - crop.midY) + abs($0.width - crop.width) < 0.06 }) { result.append(crop) }
        return result
    }

    private static func framed(_ ratio: Double, _ scale: Double, around p: CGPoint) -> CGRect {
        let width = min(1, ratio) * scale, height = width / ratio
        return CGRect(x: min(max(p.x - width / 2, 0), 1 - width), y: min(max(p.y - height / 2, 0), 1 - height), width: width, height: height)
    }

    /// Tries sizes and places. `ratio` is that of the unit rectangle, `place` a wanted position from left to right.
    private static func best(_ subject: Subject, _ ratio: Double, scales: [Double] = [1, 0.94, 0.88, 0.82], place: Double? = nil) -> CGRect? {
        var result: CGRect?, top = -Double.infinity
        for scale in scales {
            let size = framed(ratio, scale, around: .zero).size
            // Some air around the subject, except where it already touches the border of the photo.
            let air = CGSize(width: size.width * 0.04, height: size.height * 0.05), box = subject.box
            let need = CGRect(x: box.minX - air.width, y: box.minY - air.height, width: box.width + 2 * air.width, height: box.height + 2 * air.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard need.width <= size.width, need.height <= size.height else { continue }
            for i in 0...24 {
                for j in 0...24 {
                    let rect = CGRect(x: (1 - size.width) * Double(i) / 24, y: (1 - size.height) * Double(j) / 24, width: size.width, height: size.height)
                    guard rect.insetBy(dx: -1e-6, dy: -1e-6).contains(need) else { continue }
                    let x = (subject.focus.x - rect.minX) / rect.width, y = (subject.focus.y - rect.minY) / rect.height
                    // Thirds, or the middle for a calm, symmetric picture. Eyes belong into the upper third.
                    let across = place.map { abs(x - $0) } ?? min(abs(x - 1.0 / 3), abs(x - 2.0 / 3), abs(x - 0.5) + 0.03)
                    if place != nil, across > 0.08 { continue }
                    let down = subject.kind != .thing ? abs(y - 0.36) : min(abs(y - 1.0 / 3), abs(y - 2.0 / 3), abs(y - 0.5))
                    let score = -across - 1.3 * down - 0.9 * (1 - scale) - 0.05 * hypot(rect.midX - 0.5, rect.midY - 0.5)
                    if score > top { (top, result) = (score, rect) }
                }
            }
        }
        return result
    }
}
