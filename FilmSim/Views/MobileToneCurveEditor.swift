import SwiftUI

/// Normalized control points; the stroke uses the same PCHIP evaluator as the GPU LUT.
struct MobileToneCurveEditor: View {
    @Binding var points: [CurvePoint]
    var tint: Color = MobileTheme.accent
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    @State private var selected: Int?
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 9) {
            GeometryReader { geometry in
                let size = geometry.size
                Canvas { context, canvasSize in
                    var grid = Path()
                    for i in 0...4 {
                        let x = canvasSize.width * CGFloat(i) / 4
                        let y = canvasSize.height * CGFloat(i) / 4
                        grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: canvasSize.height))
                        grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: canvasSize.width, y: y))
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)
                    var diagonal = Path()
                    diagonal.move(to: CGPoint(x: 0, y: canvasSize.height))
                    diagonal.addLine(to: CGPoint(x: canvasSize.width, y: 0))
                    context.stroke(diagonal, with: .color(.white.opacity(0.14)), style: StrokeStyle(lineWidth: 0.7, dash: [3, 4]))
                    var curve = Path()
                    for i in 0...192 {
                        let x = Double(i) / 192
                        let y = ToneCurves.sample(points: points, at: x)
                        let p = CGPoint(x: x * canvasSize.width, y: (1-y) * canvasSize.height)
                        if i == 0 { curve.move(to: p) } else { curve.addLine(to: p) }
                    }
                    context.stroke(curve, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    for (index, point) in points.enumerated() {
                        let position = CGPoint(x: point.x * canvasSize.width, y: (1-point.y) * canvasSize.height)
                        let radius: CGFloat = selected == index ? 6 : 4
                        let circle = Path(ellipseIn: CGRect(x: position.x-radius, y: position.y-radius, width: radius*2, height: radius*2))
                        context.fill(circle, with: .color(selected == index ? tint : MobileTheme.surface))
                        context.stroke(circle, with: .color(tint), lineWidth: 1.5)
                    }
                }
                .background(Color.black.opacity(0.18))
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    if !dragging {
                        dragging = true
                        let nearest = points.indices.min { distance(points[$0], value.startLocation, size) < distance(points[$1], value.startLocation, size) }
                        if let nearest, distance(points[nearest], value.startLocation, size) < 25 {
                            selected = nearest
                            onBegin()
                        } else if points.count < 12 {
                            let x = min(0.98, max(0.02, value.startLocation.x / size.width))
                            let y = min(1, max(0, 1 - value.startLocation.y / size.height))
                            if !points.contains(where: { abs($0.x - x) < 0.018 }) {
                                onBegin()
                                var next = points
                                next.append(CurvePoint(x: x, y: y))
                                next.sort { $0.x < $1.x }
                                points = next
                                selected = next.firstIndex { $0.x == x }
                            } else { selected = nil }
                        } else { selected = nil }
                    }
                    guard let index = selected, points.indices.contains(index) else { return }
                    var next = points
                    let y = min(1, max(0, 1-value.location.y/size.height))
                    let x: Double
                    if index == 0 { x = 0 }
                    else if index == points.count-1 { x = 1 }
                    else { x = min(points[index+1].x-0.018, max(points[index-1].x+0.018, value.location.x/size.width)) }
                    next[index] = CurvePoint(x: x, y: y)
                    points = next
                }.onEnded { _ in
                    if dragging { onEnd() }
                    dragging = false
                })
            }
            .frame(height: 145)
            .padding(.horizontal, 7)
            HStack(spacing: 12) {
                Text(selectedDescription)
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(MobileTheme.secondary)
                Spacer(minLength: 0)
                Button {
                    guard let index = selected, index > 0, index < points.count-1 else { return }
                    onBegin()
                    points.remove(at: index)
                    selected = nil
                    onEnd()
                } label: { Image(systemName: "minus.circle").font(.system(size: 15)) }
                    .disabled(selected == nil || selected == 0 || selected == points.count-1)
                    .accessibilityLabel("删除选中的控制点")
            }
        }
        .onDisappear { if dragging { onEnd() } }
    }

    private func distance(_ point: CurvePoint, _ position: CGPoint, _ size: CGSize) -> Double {
        hypot(point.x*size.width-position.x, (1-point.y)*size.height-position.y)
    }

    private var selectedDescription: String {
        guard let index = selected, points.indices.contains(index) else { return "轻点添加控制点 · 拖动调整" }
        return String(format: "输入 %03d  ·  输出 %03d", Int(points[index].x*255), Int(points[index].y*255))
    }
}
