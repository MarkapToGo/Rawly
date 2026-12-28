import SwiftUI

struct HistogramView: View {
    let bins: [SIMD3<Float>]

    var body: some View {
        Canvas { context, size in
            guard bins.count == 256 else { return }
            context.blendMode = .plusLighter
            for (channel, color) in [Color.red, .green, .blue].enumerated() {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (i, bin) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: size.width * CGFloat(i) / 255, y: size.height * (1 - CGFloat(bin[channel].squareRoot()))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(color.opacity(0.6)))
            }
        }
        .background(.black.opacity(0.35))
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement()
        .accessibilityLabel("Histogram")
    }
}
