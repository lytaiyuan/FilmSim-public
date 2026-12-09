import SwiftUI
import UIKit

/// The crop and geometry editor: a full-screen surface with the picture, a
/// resizable crop frame and the ratio / rotation / mirror controls.
///
/// The preview and the committed edit share one definition of the geometry:
/// `CropDraft` holds the frame (canvas-normalised), the fine angle, the quarter
/// turns and the mirrors, and `CropGeometry` derives both the on-screen
/// placement and the crop rectangle the engine receives. Nothing is rendered
/// while the user adjusts; confirming writes the geometry into the photo's
/// non-destructive edit and the normal preview/export applies it.
@MainActor
struct CropEditorView: View {
    @Bindable var session: MobileSession
    @Environment(\.dismiss) private var dismiss

    @State private var draft = CropDraft.fullFrame
    @State private var canvasSize = CGSize.zero
    @State private var history: [CropDraft] = []
    @State private var interactionStart: CropDraft?
    @State private var showsCustomRatio = false
    @State private var customWidth = "4"
    @State private var customHeight = "5"
    @State private var showsGrid = true
    @State private var gridTask: Task<Void, Never>?
    @FocusState private var customRatioFocused: CustomRatioField?

    private enum CustomRatioField: Hashable { case width, height }

    private var source: CGImage? { session.cropSource }
    private var geometry: CropGeometry? {
        guard let source else { return nil }
        return CropGeometry(sourceWidth: source.width, sourceHeight: source.height,
                            turns: draft.turns, angle: draft.angle)
    }
    private var canUndo: Bool { !history.isEmpty }
    private var editingFilmGate: Bool { session.cropScope == .filmGate }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            canvas
            panel.disabled(source == nil)
        }
        .background(MobileTheme.background.ignoresSafeArea())
        .foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .tint(MobileTheme.accent)
        .interactiveDismissDisabled()
        .sheet(isPresented: $showsCustomRatio) { customRatioSheet }
        .onChange(of: source != nil, initial: true) { _, ready in
            guard ready else { return }
            draft = session.cropInitialDraft
            flashGrid()
            fadeGrid()
        }
        .onChange(of: canvasSize) { _, size in
            guard let geometry else { return }
            draft = geometry.fittedToViewport(draft, in: geometry.frameBounds(in: size))
        }
        .onDisappear { gridTask?.cancel() }
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack(spacing: 16) {
            Button("取消") { cancel() }
                .font(.system(size: 15))
                .foregroundStyle(MobileTheme.text)
                .accessibilityIdentifier("crop-cancel")
            Spacer()
            Text(editingFilmGate ? "片门取景" : "裁切").font(.system(size: 15, weight: .medium))
            Spacer()
            Button { undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!canUndo)
                .accessibilityLabel("撤销")
                .accessibilityIdentifier("crop-undo")
            Button { reset() } label: { Image(systemName: "arrow.counterclockwise") }
                .disabled(source == nil)
                .accessibilityLabel("重置裁切")
                .accessibilityIdentifier("crop-reset")
            Button("完成") { commit() }
                .disabled(source == nil)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MobileTheme.accent)
                .accessibilityIdentifier("crop-done")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 18)
        .frame(height: 52)
    }

    @ViewBuilder
    private var canvas: some View {
        if let source, let geometry {
            CropCanvas(source: source, geometry: geometry, draft: $draft, viewportSize: $canvasSize,
                       showsGrid: showsGrid,
                       onInteractionBegan: beginInteraction,
                       onInteractionEnded: endInteraction)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = session.cropSourceError {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 22))
                Text(error).font(.system(size: 12)).multilineTextAlignment(.center)
                Button("重试") { session.retryCropSource() }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(MobileTheme.accent)
            }
            .foregroundStyle(MobileTheme.secondary)
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                ProgressView().tint(MobileTheme.accent)
                Text("正在准备图片").font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var panel: some View {
        VStack(spacing: 14) {
            if editingFilmGate {
                Text("选框比例由片门画幅决定")
                    .font(.system(size: 12))
                    .foregroundStyle(MobileTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                    .accessibilityIdentifier("film-gate-crop-ratio")
            } else {
                ratioRow
            }
            angleRow
            actionRow
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(MobileTheme.surface)
    }

    private var ratioRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(CropRatio.allCases) { ratio in
                        Button { select(ratio) } label: {
                            Text(ratio.title)
                                .font(.system(size: 12, weight: draft.ratio == ratio ? .semibold : .regular))
                                .foregroundStyle(draft.ratio == ratio ? MobileTheme.accent : MobileTheme.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(draft.ratio == ratio ? MobileTheme.accent : .clear))
                        }
                        .accessibilityIdentifier("crop-ratio-\(ratio.rawValue)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            Button { swapRatio() } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 13))
                    .frame(width: 42, height: 32)
                    .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            .disabled(!draft.ratio.canSwap && !(draft.ratio == .custom && draft.customRatio != nil && draft.customRatio != 1))
            .foregroundStyle(MobileTheme.text)
            .accessibilityLabel("横竖比例互换")
            .accessibilityIdentifier("crop-swap")
        }
    }

    private var angleRow: some View {
        HStack(spacing: 10) {
            Text("旋转").font(.system(size: 11)).foregroundStyle(MobileTheme.text)
            MobileSliderControl(title: "旋转", value: Binding(
                get: { draft.angle },
                set: { value in
                    var next = draft
                    next.angle = min(45, max(-45, value))
                    clampImage(&next)
                    draft = next
                }
            ), range: -45...45, defaultValue: 0, decimals: 1, suffix: "°",
               displayScale: 1) { editing in
                if editing { beginInteraction() } else { endInteraction() }
            }
            .frame(height: 28)
            Text(String(format: "%.1f°", draft.angle))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(abs(draft.angle) > 0.05 ? MobileTheme.accent : MobileTheme.secondary)
                .frame(width: 48, alignment: .trailing)
                .accessibilityIdentifier("crop-angle-value")
            Button("归零") { setAngle(0) }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(abs(draft.angle) > 0.05 ? MobileTheme.accent : MobileTheme.secondary)
                .disabled(abs(draft.angle) <= 0.05)
                .accessibilityIdentifier("crop-angle-zero")
        }
    }

    private var actionRow: some View {
        HStack(spacing: 9) {
            action("左转 90°", icon: "rotate.left", identifier: "crop-rotate-left") { turn(clockwise: false) }
            action("右转 90°", icon: "rotate.right", identifier: "crop-rotate-right") { turn(clockwise: true) }
            action("水平翻转", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                   identifier: "crop-flip-h") { toggleFlip(horizontal: true) }
            action("垂直翻转", icon: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                   identifier: "crop-flip-v") { toggleFlip(horizontal: false) }
        }
    }

    private func action(_ title: String, icon: String, identifier: String,
                        run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16))
                Text(title).font(.system(size: 9))
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
        }
        .foregroundStyle(MobileTheme.text)
        .accessibilityIdentifier(identifier)
    }

    private var customRatioSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("自定比例").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 12) {
                TextField("宽", text: $customWidth)
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 84)
                    .focused($customRatioFocused, equals: .width)
                    .accessibilityIdentifier("crop-custom-width")
                Text(":").foregroundStyle(MobileTheme.secondary)
                TextField("高", text: $customHeight)
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 84)
                    .focused($customRatioFocused, equals: .height)
                    .accessibilityIdentifier("crop-custom-height")
            }
            if customRatioFocused != nil {
                Button {
                    customRatioFocused = nil
                } label: {
                    Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MobileTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("crop-custom-keyboard-dismiss")
            }
            Text("输入两个大于零的数字，比例范围为 1:100 到 100:1。")
                .font(.system(size: 12)).foregroundStyle(MobileTheme.secondary)
            HStack {
                Button("取消") { showsCustomRatio = false }.foregroundStyle(MobileTheme.secondary)
                Spacer()
                Button("应用") { applyCustom() }
                    .disabled(customInputRatio == nil)
                    .foregroundStyle(MobileTheme.accent)
                    .accessibilityIdentifier("crop-custom-apply")
            }
            .font(.system(size: 13, weight: .medium))
        }
        .padding(20)
        .presentationDetents([.height(240)])
        .presentationBackground(MobileTheme.surface)
    }

    // MARK: State

    private func beginInteraction() {
        guard interactionStart == nil else { return }
        interactionStart = draft
        flashGrid()
    }

    private func endInteraction() {
        defer { interactionStart = nil }
        if let start = interactionStart, start != draft { pushHistory(start) }
        fadeGrid()
    }

    /// The grid is shown while the frame is being manipulated and fades out a
    /// moment after the gesture settles.
    private func flashGrid() {
        gridTask?.cancel()
        showsGrid = true
    }

    private func fadeGrid() {
        gridTask?.cancel()
        gridTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            showsGrid = false
        }
    }

    private func pushHistory(_ value: CropDraft) {
        history.append(value)
        if history.count > 60 { history.removeFirst(history.count-60) }
    }

    private func mutate(_ change: (inout CropDraft) -> Void) {
        var next = draft
        change(&next)
        clampImage(&next)
        guard next != draft else { return }
        pushHistory(draft)
        draft = next
        flashGrid()
        fadeGrid()
    }

    private func select(_ ratio: CropRatio) {
        if ratio == .custom {
            let pair = CropRatio.customComponents(draft.customRatio ?? 4.0/5.0)
            customWidth = pair.width
            customHeight = pair.height
            showsCustomRatio = true
        } else if ratio != draft.ratio {
            mutate { value in
                value.ratio = ratio
                fitRatio(&value)
            }
        }
    }

    private func swapRatio() {
        mutate { value in
            if value.ratio == .custom, let custom = value.customRatio, custom != 1 {
                value.customRatio = 1/custom
            } else if value.ratio.canSwap {
                value.ratio = value.ratio.swapped
            } else {
                return
            }
            fitRatio(&value)
        }
    }

    private var customInputRatio: Double? {
        func number(_ text: String) -> Double? {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return Double(value) ?? (try? Double(value, format: .number.locale(.current)))
        }
        guard let width = number(customWidth), let height = number(customHeight),
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let ratio = width/height
        return (0.01...100).contains(ratio) ? ratio : nil
    }

    private func applyCustom() {
        guard let ratio = customInputRatio else { return }
        showsCustomRatio = false
        guard draft.ratio != .custom || draft.customRatio != ratio else { return }
        mutate { value in
            value.ratio = .custom
            value.customRatio = ratio
            fitRatio(&value)
        }
    }

    private func fitRatio(_ value: inout CropDraft, inside frameLimit: CGRect? = nil) {
        guard let source else { return }
        let geometry = CropGeometry(sourceWidth: source.width, sourceHeight: source.height,
                                    turns: value.turns, angle: value.angle)
        if let ratio = geometry.canvasRatio(value) {
            let viewport = geometry.frameBounds(in: canvasSize)
            let bounds = frameLimit.map { viewport.intersection($0) } ?? viewport
            value.frame = geometry.fittedFrame(normalizedRatio: ratio, draft: value, in: bounds)
        }
    }

    private func setAngle(_ value: Double) {
        mutate { $0.angle = value }
    }

    private func turn(clockwise: Bool) {
        guard let geometry else { return }
        mutate { value in
            value = geometry.turned(value, clockwise: clockwise)
            if let gateRatio = session.cropGateAspect(turns: value.turns), let previous = value.customRatio,
               abs(gateRatio-previous) > 1e-9 {
                value.customRatio = gateRatio
                fitRatio(&value, inside: value.frame)
            }
        }
    }

    private func toggleFlip(horizontal: Bool) {
        guard let geometry else { return }
        mutate { $0 = geometry.flipped($0, horizontal: horizontal) }
    }

    private func undo() {
        guard let previous = history.popLast() else { return }
        draft = previous
        flashGrid()
        fadeGrid()
    }

    private func reset() {
        mutate { value in
            value = .fullFrame
            if let ratio = session.cropGateAspect(turns: value.turns) {
                value.ratio = .custom
                value.customRatio = ratio
                fitRatio(&value)
            }
        }
    }

    private func clampImage(_ value: inout CropDraft) {
        guard let source else { return }
        let geometry = CropGeometry(sourceWidth: source.width, sourceHeight: source.height,
                                    turns: value.turns, angle: value.angle)
        value = geometry.constrained(value, in: geometry.frameBounds(in: canvasSize))
    }

    private func cancel() {
        session.cancelCropEditing()
        dismiss()
    }

    private func commit() {
        if session.commitCrop(draft) { dismiss() }
    }
}

// MARK: - Canvas

/// The interactive picture + crop frame. One drag on the picture pans it under
/// the frame; handles resize the frame; pinch zooms the picture.
private struct CropCanvas: View {
    let source: CGImage
    let geometry: CropGeometry
    @Binding var draft: CropDraft
    @Binding var viewportSize: CGSize
    let showsGrid: Bool
    let onInteractionBegan: () -> Void
    let onInteractionEnded: () -> Void

    @GestureState private var interacting = false
    @State private var gestureStart: CropDraft?
    @State private var zoomStart: CropDraft?

    var body: some View {
        GeometryReader { proxy in
            let canvas = geometry.canvasRect(in: proxy.size)
            let frame = geometry.frameRect(draft, in: canvas)
            ZStack(alignment: .topLeading) {
                Color.black
                picture(canvas: canvas)
                mask(size: proxy.size, frame: frame)
                frameOverlay(frame: frame)
                handles(frame: frame)
            }
            .contentShape(Rectangle())
            .gesture(editGesture(canvas: canvas, bounds: geometry.frameBounds(in: proxy.size)))
            .onChange(of: proxy.size, initial: true) { _, size in viewportSize = size }
            .onChange(of: interacting) { _, active in
                if !active, gestureStart != nil {
                    gestureStart = nil
                    zoomStart = nil
                    onInteractionEnded()
                }
            }
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("crop-canvas")
            .accessibilityValue(draft.diagnosticValue + ";inside=" + (geometry.frameInsideImage(draft) ? "1" : "0"))
        }
    }

    private func picture(canvas: CGRect) -> some View {
        Image(decorative: source, scale: 1)
            .resizable()
            .frame(width: canvas.width, height: canvas.height)
            .transformEffect(geometry.pictureTransform(draft, in: canvas.size))
            .position(x: canvas.midX, y: canvas.midY)
            .allowsHitTesting(false)
    }

    private func mask(size: CGSize, frame: CGRect) -> some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: size))
            path.addRect(frame)
        }
        .fill(Color.black.opacity(0.56), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private func frameOverlay(frame: CGRect) -> some View {
        ZStack {
            Rectangle()
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 1)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            if showsGrid {
                Path { path in
                    for step in 1...2 {
                        let x = frame.minX + frame.width*CGFloat(step)/3
                        path.move(to: CGPoint(x: x, y: frame.minY))
                        path.addLine(to: CGPoint(x: x, y: frame.maxY))
                        let y = frame.minY + frame.height*CGFloat(step)/3
                        path.move(to: CGPoint(x: frame.minX, y: y))
                        path.addLine(to: CGPoint(x: frame.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 0.7)
            }
        }
        .allowsHitTesting(false)
    }

    private func handles(frame: CGRect) -> some View {
        ZStack {
            ForEach(CropHandle.allCases, id: \.self) { handle in
                handleMark(handle, at: handle.position(in: frame))
            }
        }
    }

    private func handleMark(_ handle: CropHandle, at point: CGPoint) -> some View {
        // Generous 44 pt target, drawn as a small white mark.
        let corner = handle == .topLeft || handle == .topRight || handle == .bottomLeft || handle == .bottomRight
        return ZStack {
            Color.clear.frame(width: 44, height: 44)
            if corner {
                CornerMark()
                    .stroke(Color.white, lineWidth: 2.5)
                    .frame(width: 16, height: 16)
                    .rotationEffect(.degrees(cornerAngle(handle)))
            } else {
                Capsule().fill(Color.white)
                    .frame(width: horizontalEdge(handle) ? 22 : 3,
                           height: horizontalEdge(handle) ? 3 : 22)
            }
        }
        .contentShape(Rectangle())
        .position(point)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("裁切控制点")
        .accessibilityIdentifier("crop-handle-\(handle)")
    }

    private func cornerAngle(_ handle: CropHandle) -> Double {
        switch handle {
        case .topLeft: 0
        case .topRight: 90
        case .bottomRight: 180
        case .bottomLeft: 270
        default: 0
        }
    }

    private func horizontalEdge(_ handle: CropHandle) -> Bool {
        handle == .top || handle == .bottom
    }

    // MARK: Gestures

    private func editGesture(canvas: CGRect, bounds: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1).simultaneously(with: MagnifyGesture())
            .updating($interacting) { _, active, _ in active = true }
            .onChanged { value in
                guard canvas.width > 0, canvas.height > 0 else { return }
                if gestureStart == nil {
                    gestureStart = draft
                    onInteractionBegan()
                }
                if let pinch = value.second {
                    if zoomStart == nil { zoomStart = draft }
                    guard let zoomStart else { return }
                    let anchor = CGPoint(x: (pinch.startLocation.x-canvas.minX)/canvas.width,
                                         y: (pinch.startLocation.y-canvas.minY)/canvas.height)
                    draft = geometry.magnified(zoomStart, magnification: pinch.magnification, anchor: anchor)
                } else if let drag = value.first, let start = gestureStart, zoomStart == nil {
                    let delta = CGSize(width: drag.translation.width/canvas.width,
                                       height: drag.translation.height/canvas.height)
                    var next = start
                    if let handle = nearestHandle(to: drag.startLocation, in: geometry.frameRect(start, in: canvas)) {
                        let minimum = CGSize(width: 44/canvas.width, height: 44/canvas.height)
                        next.frame = geometry.dragged(start, handle: handle, delta: delta, minimum: minimum, in: bounds)
                    } else {
                        next.pan = CGSize(width: start.pan.width+delta.width, height: start.pan.height+delta.height)
                        next.pan = geometry.clampedPan(next)
                    }
                    draft = next
                }
            }
    }

    /// Adjacent touch targets can overlap on small crops. Use the nearest
    /// handle instead of making their order in the view decide the gesture.
    private func nearestHandle(to point: CGPoint, in frame: CGRect) -> CropHandle? {
        var nearest: CropHandle?
        var distance = CGFloat.infinity
        for handle in CropHandle.allCases {
            let center = handle.position(in: frame)
            let dx = point.x-center.x, dy = point.y-center.y
            let square = dx*dx+dy*dy
            if abs(dx) <= 22, abs(dy) <= 22, square < distance {
                nearest = handle
                distance = square
            }
        }
        return nearest
    }

}

private struct CornerMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
