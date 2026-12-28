import AVFoundation
import RawlyEngine
import SwiftUI

extension VideoModel {
    var motion: Motion { recipe.motion ?? Motion() }

    static let speeds = [0.125, 0.25, 0.5, 1, 2, 4]

    func setSpeed(_ speed: Double) {
        apply { change in var motion = change.motion ?? Motion(); motion.speed = speed; change.motion = motion == Motion() ? nil : motion }
        applySpeed()
    }

    /// The preview plays the recorded frames slower. The new frames in between are computed when saving.
    func applySpeed() {
        let speed = Float(showsOriginal ? 1 : motion.speed)
        guard player.defaultRate != speed else { return }
        player.currentItem?.audioTimePitchAlgorithm = .spectral
        player.defaultRate = speed
        if player.rate != 0 { player.rate = speed }
    }

    /// Watches the clip once, then the slider only changes how closely the picture follows the camera.
    func startStabilizing() {
        guard let source, stabilizing == nil else { return }
        if motion.stabilization == 0 { apply { change in var motion = change.motion ?? Motion(); motion.stabilization = 50; change.motion = motion } }
        stabilizeProgress = 0
        stabilizing = Task {
            defer { stabilizing = nil; stabilizeProgress = nil }
            do {
                try await Stabilizer.analyze(source) { value in Task { @MainActor in if self.stabilizeProgress != nil { self.stabilizeProgress = value } } }
                refresh()
            } catch { if !Task.isCancelled { notice = "The movement of this video could not be measured." } }
        }
    }

    var stabilization: Binding<Double> {
        Binding { self.motion.stabilization } set: { value in
            self.change { change in var motion = change.motion ?? Motion(); motion.stabilization = value; change.motion = motion == Motion() ? nil : motion }
        }
    }
}

struct MotionPanel: View {
    let model: VideoModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let progress = model.stabilizeProgress {
                ProgressView(value: progress) { Text("Measuring the movement…").font(.footnote).foregroundStyle(.secondary) }.frame(minHeight: 44)
            } else if model.motion.stabilization > 0 {
                SliderRow(value: model.stabilization, range: 0...100, title: Text("Stabilization"), valueLabel: model.motion.stabilization.rounded().formatted(), step: 5, resetValue: 0) { model.endChange() }
            } else {
                Button("Stabilize", systemImage: "gyroscope") { model.startStabilizing() }.buttonStyle(.glass).frame(maxWidth: .infinity, minHeight: 44)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Speed").font(.subheadline)
                Picker("Speed", selection: Binding { model.motion.speed } set: { model.setSpeed($0) }) {
                    ForEach(VideoModel.speeds, id: \.self) { speed in Text(verbatim: Self.label(speed)).accessibilityLabel(Text("\(speed.formatted()) times the speed")).tag(speed) }
                }
                .pickerStyle(.segmented).labelsHidden()
                if model.motion.speed < 1 {
                    Text("Missing frames are added when you save. The preview can look less smooth.").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }

    private static func label(_ speed: Double) -> String {
        switch speed { case 0.125: "⅛×"; case 0.25: "¼×"; case 0.5: "½×"; default: "\(Int(speed))×" }
    }
}
