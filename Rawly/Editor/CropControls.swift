import RawlyEngine
import SwiftUI

enum CropDial: String, CaseIterable, Identifiable {
    case straighten, vertical, horizontal, lens
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self { case .straighten: "Straighten"; case .vertical: "Vertical"; case .horizontal: "Horizontal"; case .lens: "Curved Lines" }
    }
    var symbol: String {
        switch self { case .straighten: "level"; case .vertical: "trapezoid.and.line.vertical"; case .horizontal: "trapezoid.and.line.horizontal"; case .lens: "camera.metering.matrix" }
    }
    var range: ClosedRange<Double> { self == .straighten ? -45...45 : -100...100 }
    var path: WritableKeyPath<Geometry, Double> {
        switch self { case .straighten: \.straighten; case .vertical: \.perspectiveVertical; case .horizontal: \.perspectiveHorizontal; case .lens: \.lensCurve }
    }
    func label(_ value: Double) -> String {
        self == .straighten ? value.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))) + "°"
            : value.rounded().formatted(.number.sign(strategy: .always(includingZero: false)))
    }
}

extension EditorModel {
    func value(_ dial: CropDial) -> Binding<Double> {
        Binding { self.recipe.geometry[keyPath: dial.path] } set: { value in self.change { $0.geometry[keyPath: dial.path] = value } }
    }
}

/// Turn, flip, level and aspect ratio.
struct CropButtons: View {
    let model: EditorModel
    @Binding var aspect: CropAspect

    var body: some View {
        HStack(spacing: 20) {
            Button("Flip", systemImage: "arrow.trianglehead.left.and.right.righttriangle.left.righttriangle.right") { model.apply { $0.geometry.flipHorizontally() } }
            Button("Rotate", systemImage: "rotate.right") { model.apply { $0.geometry.rotateClockwise() } }
            Button("Straighten Automatically", systemImage: "level") { Task { await model.straightenAutomatically() } }
            Menu("Aspect Ratio", systemImage: "aspectratio") {
                Picker("Aspect Ratio", selection: $aspect) {
                    ForEach(CropAspect.allCases) { $0.title.tag($0) }
                }
                .pickerStyle(.inline)
            }
            .menuIndicator(.hidden)
            Button("Reset Crop", systemImage: "arrow.counterclockwise") { aspect = .free; model.apply { $0.geometry = Geometry() } }
                .disabled(model.recipe.geometry.isIdentity)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.title3)
        .onChange(of: aspect) { _, new in
            let frame = model.displaySize, crop = model.recipe.geometry.crop
            guard let ratio = new.ratio(for: frame, isLandscape: crop.width * frame.width >= crop.height * frame.height), frame.width > 0 else { return }
            model.apply { $0.geometry.crop = CropMath.fit(ratio * frame.height / frame.width, around: crop) }
        }
    }
}
