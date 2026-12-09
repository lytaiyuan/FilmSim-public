import SwiftUI

/// Film exposure and scan settings. Finished-image geometry belongs to Crop;
/// none of these controls substitutes post-render rotation for gate framing.
///
/// The panel is one scrollable column of labelled groups rather than a list of
/// disclosure rows: the framing editor is a full-width card at the top, every
/// choice is a visible chip, and the advanced seeds sit at the bottom.
@MainActor
struct MobileFilmEdgePanel: View {
    @Bindable var session: MobileSession
    @FocusState private var focusedSeed: SeedField?

    private enum SeedField: Hashable { case camera, advance }

    private static let formats: [EdgeOption<String>] = [
        .init("135_full", "135 · 全画幅"), .init("135_half", "135 · 半格"),
        .init("135_xpan", "135 · XPan"), .init("120_645", "120 · 6 × 4.5"),
        .init("120_6x6", "120 · 6 × 6"), .init("120_6x7", "120 · 6 × 7"),
        .init("120_6x8", "120 · 6 × 8"), .init("120_6x9", "120 · 6 × 9"),
        .init("120_6x12", "120 · 6 × 12"), .init("120_6x17", "120 · 6 × 17")
    ]
    private static let modes: [EdgeOption<String>] = [
        .init("strip", "片条"), .init("filed", "单格")
    ]
    private static let carriers: [EdgeOption<String>] = [
        .init("none", "无"), .init("black", "黑色片夹"), .init("open", "扫描光")
    ]
    private static let orientations: [EdgeOption<String>] = [
        .init("auto", "自动"), .init("landscape", "横向"), .init("portrait", "竖向")
    ]
    private static let gates: [EdgeOption<String>] = [
        .init("auto", "自动"), .init("square", "方角"), .init("rounded", "圆角"),
        .init("eared", "带耳"), .init("shouldered", "带肩"), .init("kicked", "外撇")
    ]
    private static let holes: [EdgeOption<Bool>] = [
        .init(true, "透亮"), .init(false, "黑色")
    ]

    private var strip: Bool { session.edit.edgeMode == "strip" }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle("片边", isOn: Binding(get: { session.edit.edgeEnabled },
                                        set: { session.setFilmEdgeEnabled($0) }))
                .font(.system(size: 13, weight: .semibold))
                .tint(MobileTheme.accent).controlSize(.mini)

            if session.edit.edgeEnabled {
                framingCard

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("画幅与扫描")
                    EdgeChipRow(title: "画幅", options: Self.formats, selection: binding(\.edgeFormat))
                    EdgeChipRow(title: "扫描范围", options: Self.modes, selection: binding(\.edgeMode))
                    if strip {
                        EdgeChipRow(title: "胶片外缘", options: Self.carriers, selection: binding(\.edgeCarrier))
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("片门")
                    EdgeChipRow(title: "片门方向", options: Self.orientations,
                                selection: binding(\.edgeGateOrientation))
                    EdgeChipRow(title: "片门形状", options: Self.gates, selection: binding(\.edgeGate))
                    if strip, session.edit.edgeFormat.hasPrefix("135") {
                        EdgeChipRow(title: "齿孔", options: Self.holes, selection: binding(\.edgeHoles))
                    }
                    frameNumberRow
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("边缘光线")
                    adjustment("边缘灰雾", key: \.edgeFog, defaultValue: 1)
                    adjustment("片轴漏光", key: \.edgeLeaks, defaultValue: 0)
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("机身与过片")
                    seedRow("机身", key: \.edgeCameraSeed, field: .camera, randomRange: 1...999)
                    seedRow("过片", key: \.edgeFrameSeed, field: .advance, randomRange: 1...Int(Int32.max))
                }
            } else {
                Text("开启后会把片边、齿孔、片号与边缘光线叠加到成片上。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: focusedSeed) { previous, current in
            if previous != nil { session.endGesture() }
            if current != nil { session.beginGesture() }
        }
        .onDisappear {
            if focusedSeed != nil { session.endGesture() }
        }
    }

    // MARK: - Framing

    /// The gate framing editor used to be a small text link beside the gate
    /// orientation menu. It is the only control that changes the visible crop,
    /// so it gets a whole card of its own.
    private var framingCard: some View {
        Button {
            focusedSeed = nil
            session.beginCropEditing(scope: .filmGate)
        } label: {
            HStack(spacing: 13) {
                Image(systemName: "crop.rotate")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(width: 40, height: 40)
                    .background(MobileTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("裁切与旋转")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MobileTheme.text)
                    Text(framingAdjusted ? "已调整片门取景，点按继续编辑" : "调整片门内的取景、旋转与翻转")
                        .font(.system(size: 10))
                        .foregroundStyle(MobileTheme.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 4)
                if framingAdjusted {
                    Text("已调整")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(MobileTheme.accent)
                        .padding(.horizontal, 8).frame(height: 19)
                        .background(MobileTheme.accent.opacity(0.12), in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(MobileTheme.secondary)
            }
            .padding(.horizontal, 13).padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileTheme.accent.opacity(0.38)))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("film-edge-open-framing")
        .accessibilityHint("打开片门取景的裁切与旋转编辑器")
    }

    private var framingAdjusted: Bool {
        let edit = session.edit
        return abs(edit.edgeCropX) > 0.0001 || abs(edit.edgeCropY) > 0.0001
            || abs(edit.edgeCropWidth - 1) > 0.0001 || abs(edit.edgeCropHeight - 1) > 0.0001
            || edit.edgeQuarterTurns != 0 || abs(edit.edgeRotationDegrees) > 0.01
            || edit.edgeFlipHorizontal || edit.edgeFlipVertical
    }

    // MARK: - Rows

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(MobileTheme.secondary)
            Rectangle().fill(MobileTheme.line).frame(height: 1)
        }
        .padding(.top, 2)
    }

    private var frameNumberRow: some View {
        HStack(spacing: 10) {
            Text("片号").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                .frame(width: 54, alignment: .leading)
            Spacer(minLength: 0)
            Stepper(value: binding(\.edgeFrame), in: 0...99) {
                Text(session.edit.edgeFrame == 0 ? "自动" : String(format: "%02d", session.edit.edgeFrame))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .controlSize(.small)
            .accessibilityLabel("片号")
        }
        .frame(minHeight: 40)
    }

    private func seedRow(_ title: String, key: WritableKeyPath<MobileEdit, Int>,
                         field: SeedField, randomRange: ClosedRange<Int>) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                .frame(width: 54, alignment: .leading)
            Spacer(minLength: 4)
            TextField("编号", value: Binding(get: { session.edit[keyPath: key] }, set: { value in
                session.updateEdit { $0[keyPath: key] = min(Int(Int32.max), max(0, value)) }
            }), format: .number.grouping(.never))
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .keyboardType(.numberPad).textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .padding(.horizontal, 10)
                .frame(width: 96, height: 32)
                .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                .focused($focusedSeed, equals: field)
                .accessibilityLabel("\(title)编号")
            if focusedSeed == field {
                Button {
                    focusedSeed = nil
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(MobileTheme.accent)
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("收起键盘")
            }
            Button {
                session.endGesture()
                focusedSeed = nil
                let current = session.edit[keyPath: key]
                let candidate = Int.random(in: randomRange.lowerBound..<randomRange.upperBound)
                let value = candidate >= current ? candidate + 1 : candidate
                session.updateEdit { $0[keyPath: key] = value }
            } label: {
                Image(systemName: "shuffle").font(.system(size: 12))
                    .frame(width: 34, height: 34)
                    .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain).foregroundStyle(MobileTheme.accent)
            .accessibilityLabel(title == "机身" ? "更换机身" : "重新过片")
        }
        .frame(minHeight: 40)
    }

    private func binding<Value>(_ key: WritableKeyPath<MobileEdit, Value>) -> Binding<Value> {
        Binding(get: { session.edit[keyPath: key] }, set: { value in
            session.updateEdit { $0[keyPath: key] = value }
        })
    }

    private func adjustment(_ title: String, key: WritableKeyPath<MobileEdit, Double>,
                            defaultValue: Double) -> some View {
        MobileAdjustmentSlider(title: title, value: binding(key), range: 0...4,
                               defaultValue: defaultValue, decimals: 1) { editing in
            if editing { session.beginGesture() } else { session.endGesture() }
        }
    }
}

private struct EdgeOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var id: Value { value }
    init(_ value: Value, _ title: String) { self.value = value; self.title = title }
}

/// One labelled row of selection chips. The chips scroll horizontally so the
/// widest group (the formats) still fits a compact phone pane.
@MainActor
private struct EdgeChipRow<Value: Hashable>: View {
    let title: String
    let options: [EdgeOption<Value>]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                .frame(width: 54, alignment: .leading)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        ForEach(options) { option in
                            EdgeChip(title: option.title, selected: selection == option.value) {
                                selection = option.value
                            }
                            .id(option.value)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear { proxy.scrollTo(selection, anchor: .center) }
                .onChange(of: selection) { _, next in
                    proxy.scrollTo(next, anchor: .center)
                }
            }
        }
        .frame(minHeight: 44)
    }
}

@MainActor
private struct EdgeChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? MobileTheme.accent : MobileTheme.text.opacity(0.82))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(minHeight: 32)
                .background(selected ? MobileTheme.accent.opacity(0.13) : MobileTheme.raised.opacity(0.55), in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? MobileTheme.accent.opacity(0.5) : MobileTheme.line))
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
