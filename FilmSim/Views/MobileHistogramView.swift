import SwiftUI

struct MobileHistogramView: View {
    let histogram: MobileHistogram?

    var body: some View {
        Canvas { context, size in
            guard let histogram, histogram.bins.count == 1024,
                  let maximum = histogram.bins.max(), maximum > 0 else { return }
            func graph(_ values: ArraySlice<UInt32>) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in values.enumerated() {
                    path.addLine(to: CGPoint(x: Double(index) / 255 * size.width,
                        y: size.height * (1 - Double(value) / Double(maximum))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()
                return path
            }
            let luma = graph(histogram.luma)
            context.fill(luma, with: .color(.white.opacity(0.2)))
            context.stroke(luma, with: .color(.white.opacity(0.45)), lineWidth: 0.6)
            context.blendMode = .screen
            for (bins, colour) in [(histogram.red, Color.red), (histogram.green, Color.green), (histogram.blue, Color.blue)] {
                let path = graph(bins)
                context.fill(path, with: .color(colour.opacity(0.2)))
                context.stroke(path, with: .color(colour.opacity(0.8)), lineWidth: 0.7)
            }
        }
        .padding(7)
        .frame(width: 148, height: 78)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("直方图")
        .accessibilityIdentifier("preview-histogram")
        .accessibilityValue(histogram?.accessibilityValue ?? "正在计算")
        .allowsHitTesting(false)
    }
}
