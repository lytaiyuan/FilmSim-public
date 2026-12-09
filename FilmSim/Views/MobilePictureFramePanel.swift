import SwiftUI
import CoreGraphics
import ImageIO

// MARK: - Shared frame UI helpers

/// Colour, font and thumbnail helpers shared by the mount panel, the caption
/// sheet and the signature sheet. Everything here is presentation only: the
/// model keeps the stable identities and the compositor draws the real mount.
enum MobileFrameUI {
    static func color(_ colour: MobileFrameColor) -> Color {
        Color(red: colour.red, green: colour.green, blue: colour.blue, opacity: colour.alpha)
    }

    static func color(hex: String, fallback: Color = MobileTheme.secondary) -> Color {
        guard let colour = MobileFrameColor(hex: hex) else { return fallback }
        return color(colour)
    }

    /// A schematic stand-in for the resolved Core Text style. The sheet only
    /// previews placement; the compositor remains the authority for glyphs.
    static func font(_ family: MobileFrameFontFamily, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        // The schematic sheet mirrors the design's actual faces so the preview
        // and the compositor agree about line length and character shape.
        switch family {
        case .serif:
            return .custom("Georgia", size: size)
        case .sans:
            return .custom("Helvetica Neue", size: size)
        case .mono:
            return .custom("Menlo", size: size)
        case .handwriting:
            return .custom("Snell Roundhand", size: size)
        case .italic:
            return .custom("Georgia-Italic", size: size)
        case .kai:
            return .custom("Kaiti SC", size: size)
        case .system:
            return .system(size: size)
        }
    }

    /// SwiftUI weight used by signature previews and the signature sheet.
    static func signatureWeight(_ weight: MobileSignatureWeight) -> Font.Weight {
        switch weight {
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }

    /// Mid rail tone used by the schematic previews. It never becomes mount
    /// pixels; the compositor owns the real material.
    static func railColor(_ rail: MobileFrameRail) -> Color? {
        guard rail != .none else { return nil }
        if rail == .clear { return Color(red: 0.78, green: 0.84, blue: 0.83).opacity(0.9) }
        guard let palette = MobileFrameCatalog.railPalettes[rail], !palette.isEmpty else { return nil }
        return color(hex: palette[palette.count / 2])
    }

    static func backingColor(_ preset: MobileFramePreset,
                             acrylic: MobileAcrylicBacking = .fallback) -> Color {
        if let hex = preset.backgroundColour { return color(hex: hex.hexString) }
        return color(hex: acrylic.hex)
    }

    static func presetNumber(_ preset: MobileFramePreset) -> String {
        String(format: "%02d", preset.number)
    }

    static func presetTitle(_ preset: MobileFramePreset) -> String {
        preset.name
    }
}

// MARK: - Small shared controls

/// One labelled selection chip. Shared by the preset groups, the signature
/// anchor and the font/colour rows so all choices look and speak the same.
@MainActor
struct MobileFrameChip: View {
    let title: String
    let selected: Bool
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .medium : .regular))
                .foregroundStyle(selected ? MobileTheme.accent : MobileTheme.text.opacity(0.82))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .frame(minHeight: 32)
                .background(selected ? MobileTheme.accent.opacity(0.13) : MobileTheme.raised.opacity(0.55),
                            in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? MobileTheme.accent.opacity(0.5) : MobileTheme.line))
                .padding(.vertical, 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Two- or three-way segmented control in the editor's own visual language.
/// Also used for the mount page (片边 / 画框) and the signature kind.
@MainActor
struct MobileFrameSegmented<Value: Hashable>: View {
    struct Option: Identifiable {
        let value: Value
        let title: String
        var id: Value { value }
    }

    let options: [Option]
    let selection: Value
    /// The spoken group name, e.g. "数据类型" so VoiceOver reads the context.
    var accessibilityTitle: String = ""
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                Button {
                    guard selection != option.value else { return }
                    onSelect(option.value)
                } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: selection == option.value ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(selection == option.value ? MobileTheme.accent : MobileTheme.secondary)
                        .background(selection == option.value ? MobileTheme.raised : .clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selection == option.value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(MobileTheme.raised.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MobileTheme.line))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityTitle.isEmpty ? "分段选择" : accessibilityTitle)
    }
}

/// Short, non-modal confirmation banner driven by `session.frameNotice`.
/// Tapping it dismisses early; otherwise the presenting view clears the notice
/// after a few seconds, so it never blocks the editor with an alert.
@MainActor
private struct MobileFrameNoticeBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 12, weight: .medium))
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .foregroundStyle(MobileTheme.accent)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MobileTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MobileTheme.accent.opacity(0.35)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("提示：(message)")
    }
}

// MARK: - Tool entry

/// The 「裁剪与画框」 tool in the post-development stage: one entry, two
/// independent pages. Switching pages is pure view state — it never edits the
/// photo, never re-renders and never adds an undo step. The crop page embeds
/// the existing crop controls unchanged; the frame page is the mount editor,
/// which is applied after develop, grading and crop as the rendering order
/// requires.
@MainActor
struct MobileCropFrameToolPanel: View {
    let session: MobileSession
    let cropContent: AnyView

    enum Page: String, CaseIterable, Identifiable {
        case crop, frame
        var id: String { rawValue }
        var title: String {
            switch self {
            case .crop: "裁剪"
            case .frame: "画框"
            }
        }
    }

    @State private var page: Page

    init(session: MobileSession, cropContent: AnyView) {
        self.session = session
        self.cropContent = cropContent
        _page = State(initialValue: session.isPictureFrameEnabled ? .frame : .crop)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let notice = session.frameNotice {
                // A short, non-modal confirmation from the session, e.g. a
                // caption pasted onto a photo whose mount is still off. Shown
                // briefly, then cleared through the session itself.
                MobileFrameNoticeBanner(message: notice) {
                    session.frameNotice = nil
                }
                .task(id: notice) {
                    try? await Task.sleep(nanoseconds: 3_200_000_000)
                    guard !Task.isCancelled, session.frameNotice == notice else { return }
                    session.frameNotice = nil
                }
            }
            MobileFrameSegmented(
                options: Page.allCases.map { .init(value: $0, title: $0.title) },
                selection: page,
                accessibilityTitle: "裁剪与画框分页",
                onSelect: { page = $0 })
            .accessibilityIdentifier("crop-frame-tool-pages")
            if page == .crop {
                cropContent
            } else {
                MobilePictureFramePanel(session: session)
            }
        }
    }
}

// MARK: - Mount panel

/// Frame page, top to bottom: switch, preset picker, margin, captions,
/// personal signature and reset. All mutations go through the session's frame
/// facade so undo, persistence and preview invalidation keep one path.
@MainActor
struct MobilePictureFramePanel: View {
    let session: MobileSession

    private enum Sheet: Identifiable {
        case frameLibrary
        case text(MobileFrameTextField)
        case signature(MobileSignatureKind)

        var id: String {
            switch self {
            case .frameLibrary: "frame-library"
            case .text(let field): "text-\(field.rawValue)"
            case .signature(let kind): "signature-\(kind.rawValue)"
            }
        }
    }

    @FocusState private var signatureTextFocused: Bool
    @State private var activeSheet: Sheet?
    @State private var showsResetConfirmation = false
    @State private var signaturePreview: CGImage?

    /// The signature-kind and tint enums are persistence identities without
    /// CaseIterable; the editor lists them in the documented order.
    private static let signatureKinds: [MobileSignatureKind] = [.none, .text, .png]
    private static let signatureTints: [MobileSignatureTint] = [.original, .black, .white]

    /// The panel must distinguish "no frame chosen" from the catalog's
    /// fallback preset; otherwise the summary would preview 01 while the photo
    /// has no mount at all.
    private var preset: MobileFramePreset? {
        guard let settings = session.frameSettings else { return nil }
        return MobileFrameCatalog.preset(id: settings.presetID)
    }
    private var isEnabled: Bool { session.isPictureFrameEnabled }
    private var signature: SignaturePlacement { session.frameSignature() }
    private var photo: MobilePhoto? { session.currentPhoto }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            frameSummarySection
            if session.hasUnknownFramePreset {
                warningRow("此画框需要更新版本或重新选择；当前保存的款式无法显示。")
            }
            if isEnabled {
                if let preset {
                    marginSection
                    captionSection
                    if preset.painting == .seal, session.frameSwitch(.showSeal) {
                        sealSection
                    }
                    signatureSection
                    if preset.acrylicBacked { acrylicSection }
                } else {
                    Text("这张照片保存的画框款式在当前离线不可用。请重新选择一款画框，或使用下方「重置画框」恢复。")
                        .font(.system(size: 10))
                        .foregroundStyle(MobileTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                resetSection
            } else {
                Text("当前未添加画框。照片保持显影、调色与裁剪后的原样；可在「全部画框」中选择一款，或继续选择「无」。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .frameLibrary:
                MobileFrameLibrarySheet(session: session)
                    .presentationDetents([.large])
                    .mobileSheetAppearance()
            case .text(let field):
                MobileFrameTextSheet(session: session, field: field)
            case .signature(let kind):
                MobileSignatureSheet(session: session, initialTab: kind)
            }
        }
        .confirmationDialog("重置这张照片的画框？", isPresented: $showsResetConfirmation,
                            titleVisibility: .visible) {
            Button("重置画框", role: .destructive) {
                session.resetPictureFrame()
                session.clearFrameSignatureUnavailable()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清空当前照片的画框、留白、题签与签名选择；我的签名库和片边不受影响。")
        }
        .task {
            // The first visit to 画框 starts with the classic black frame. An
            // explicit 无 choice leaves disabled settings behind, so this only
            // defaults when the photo has never carried a mount decision.
            guard session.frameSettings == nil else { return }
            session.selectFramePreset(MobileFrameSettings.defaultPresetID)
        }
        .task(id: signaturePreviewKey) {
            await loadSignaturePreview()
        }
    }

    // MARK: Header

    private var summaryPreset: MobileFramePreset? { isEnabled ? preset : nil }

    private var presetTitle: String {
        guard let summaryPreset else { return "无画框" }
        return MobileFrameUI.presetTitle(summaryPreset)
    }

    // MARK: Frame summary + picker entry

    /// A single visual anchor for the current mount. The full 20-frame browser
    /// lives in its own sheet so this editor stays a hierarchy of controls, not
    /// a wall of cards.
    private var frameSummarySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                sectionTitle("画框款式")
                Spacer(minLength: 4)
                Button {
                    activeSheet = .frameLibrary
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 11, weight: .light))
                        Text("全部画框").font(.system(size: 10))
                    }
                    .padding(.horizontal, 9)
                    .frame(minHeight: 32)
                    .background(MobileTheme.raised.opacity(0.6), in: Capsule())
                    .overlay(Capsule().strokeBorder(MobileTheme.line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileTheme.accent)
                .accessibilityLabel("全部画框")
                .accessibilityHint("打开画框库，左侧列表选款，右侧看介绍")
                .accessibilityIdentifier("frame-library-open")
            }

            Button {
                activeSheet = .frameLibrary
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if let summaryPreset {
                            MobileFramePresetPreview(preset: summaryPreset, photo: photo,
                                                     marginPercent: session.frameMargin(for: summaryPreset.id))
                                .frame(width: 98, height: 76)
                                .background(MobileTheme.background, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(MobileTheme.line))
                        } else {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(MobileTheme.background)
                                Image(systemName: "rectangle.dashed")
                                    .font(.system(size: 22, weight: .light))
                                    .foregroundStyle(MobileTheme.secondary)
                            }
                            .frame(width: 98, height: 76)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(summaryPreset.map(MobileFrameUI.presetTitle) ?? "无画框")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(MobileTheme.text)
                            .lineLimit(1)
                        Text(summaryPreset?.group.displayName ?? "不添加画框")
                            .font(.system(size: 10))
                            .foregroundStyle(MobileTheme.secondary)
                        Text(summaryPreset?.note ?? "照片保持显影、调色与裁剪后的原样，不叠加装裱、题签、印泥或签名。")
                            .font(.system(size: 9))
                            .foregroundStyle(MobileTheme.secondary.opacity(0.9))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }

                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(MobileTheme.secondary.opacity(0.7))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MobileTheme.raised.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileTheme.line))
                .contentShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("frame-summary-open")
            .accessibilityLabel("画框款式，\(presetTitle)")
            .accessibilityHint("打开画框库，左侧列表选款，右侧看介绍")
            .accessibilityValue(summaryPreset == nil ? "无画框" : "已选择")

            if summaryPreset == nil {
                Text("点「全部画框」选择款式；选择「无」可保持不装裱。")
                    .font(.system(size: 9))
                    .foregroundStyle(MobileTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Margin

    private var marginValue: Int {
        guard let preset else { return MobileFrameSettings.defaultMargin }
        return session.frameMargin(for: preset.id)
    }

    private var marginRange: ClosedRange<Double> {
        Double(MobileFrameSettings.marginRange.lowerBound)...Double(MobileFrameSettings.marginRange.upperBound)
    }

    private var marginBinding: Binding<Double> {
        Binding(get: { Double(marginValue) },
                set: { raw in
                    let value = Int(raw.rounded())
                    guard value != marginValue else { return }
                    session.setFrameMargin(value)
                })
    }

    private var marginSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                sectionTitle("留白比例")
                Spacer(minLength: 4)
                Button("恢复默认") {
                    session.resetFrameMargin()
                }
                .font(.system(size: 10))
                .foregroundStyle(marginValue == MobileFrameSettings.defaultMargin ? MobileTheme.secondary : MobileTheme.accent)
                .disabled(marginValue == MobileFrameSettings.defaultMargin)
                .accessibilityLabel("恢复默认留白比例")
            }
            MobileAdjustmentSlider(title: "留白", value: marginBinding,
                                   range: marginRange,
                                   defaultValue: Double(MobileFrameSettings.defaultMargin),
                                   decimals: 0, suffix: "%") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("留白比例")
            .accessibilityValue("\(marginValue)%")
            Text("每张照片按款式分别记忆；一步拖动只记一次撤销。默认 100%，范围 60%–160%。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Captions

    private var visibleTextFields: [MobileFrameTextField] {
        guard let preset else { return [] }
        if preset.supportsGenericCaption {
            return session.frameSwitch(.genericCaption) ? preset.textFields : []
        }
        return preset.textFields
    }

    private var captionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("题签文字")
            if let preset, preset.supportsGenericCaption {
                Toggle(isOn: Binding(get: { session.frameSwitch(.genericCaption) },
                                     set: { session.setFrameSwitch(.genericCaption, on: $0) })) {
                    Text(MobileFrameSwitchKey.genericCaption.displayName)
                        .font(.system(size: 12, weight: .medium))
                }
                .tint(MobileTheme.accent)
                .controlSize(.mini)
                .accessibilityLabel("添加题签")
                .accessibilityValue(session.frameSwitch(.genericCaption) ? "已开启" : "未开启")
                if !session.frameSwitch(.genericCaption) {
                    Text("可选通用题签：作品名、署名、年份与短句。题签与个人签名可以同时启用。")
                        .font(.system(size: 9))
                        .foregroundStyle(MobileTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(visibleTextFields.filter { $0 != .sealText }, id: \.self) { field in
                captionRow(field)
            }
            extraSwitchRows
            let warnings = session.frameWarnings()
            if !warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                        warningRow(warning.message)
                    }
                }
            }
        }
    }

    /// Preset-specific switches from the design table: 16's decorative bars,
    /// 20's brass plate and 08's seal may each be turned off.
    @ViewBuilder private var extraSwitchRows: some View {
        if let preset {
            switch preset.painting {
            case .archive:
                frameSwitchRow(.showBarcode)
            case .plaque:
                frameSwitchRow(.showPlaque)
            case .seal:
                frameSwitchRow(.showSeal)
            default:
                EmptyView()
            }
        }
    }

    private func frameSwitchRow(_ key: MobileFrameSwitchKey) -> some View {
        Toggle(isOn: Binding(get: { session.frameSwitch(key) },
                             set: { session.setFrameSwitch(key, on: $0) })) {
            Text(key.displayName).font(.system(size: 11))
        }
        .tint(MobileTheme.accent)
        .controlSize(.mini)
        .accessibilityLabel(key.displayName)
        .accessibilityValue(session.frameSwitch(key) ? "已开启" : "未开启")
    }

    private func captionStateText(_ field: MobileFrameTextField) -> String {
        let override = session.frameTextOverride(field)
        switch override.mode {
        case .custom: return "自定义"
        case .hidden: return "已隐藏"
        case .inherit:
            if let preset, preset.templateDefaultTexts[field] != nil { return "沿用模板" }
            return "未填写"
        }
    }

    private func captionRow(_ field: MobileFrameTextField) -> some View {
        let value = session.frameText(field)
        let state = captionStateText(field)
        let warnings = session.frameWarnings().filter { $0.field == field }
        return Button {
            activeSheet = .text(field)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(field.displayName).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    Spacer(minLength: 4)
                    Text(state)
                        .font(.system(size: 9))
                        .foregroundStyle(state == "已隐藏" ? Color.orange : MobileTheme.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 17)
                        .background(MobileTheme.raised, in: Capsule())
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(MobileTheme.secondary)
                }
                Text(value.isEmpty ? (state == "已隐藏" ? "不显示此字段" : "点按输入文字") : value)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(value.isEmpty ? MobileTheme.secondary : MobileTheme.text)
                    .lineLimit(1)
                ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning.message)
                        .font(.system(size: 9))
                        .foregroundStyle(Color.orange)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .background(MobileTheme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MobileTheme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("题签字段 \(field.displayName)，\(state)，\(value.isEmpty ? "无文字" : value)")
        .accessibilityHint("打开题签编辑，可修改、隐藏或恢复本款默认")
    }

    // MARK: Seal

    private var sealScaleBinding: Binding<Double> {
        Binding(get: { session.frameSealScale },
                set: { session.setFrameSealScale($0) })
    }

    private var sealSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionTitle("印章")
                Spacer(minLength: 4)
                Button("恢复默认印章") {
                    session.resetFrameSealAppearance()
                }
                .font(.system(size: 10))
                .foregroundStyle(MobileTheme.accent)
                .accessibilityLabel("恢复默认印章文字、字体、样式与大小")
            }
            captionRow(.sealText)
            Text(session.frameSettings?.sealPreset?.title ?? "旧版方印 · 编辑印文后可更换印式")
                .font(.system(size: 11))
                .foregroundStyle(MobileTheme.secondary)
            MobileAdjustmentSlider(title: "印章大小", value: sealScaleBinding,
                                   range: MobileFrameSettings.sealScaleRange,
                                   defaultValue: MobileFrameSettings.defaultSealScale,
                                   decimals: 2, suffix: "×") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("印章大小")
            .accessibilityValue(String(format: "%.2f 倍", session.frameSealScale))
            Text("点按印文，输入一至六个汉字并选择印式。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Signature

    private var signatureSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("个人签名")
            Text("签名只印在当前照片上；我的签名库中的已有签名不会自动套用到新照片。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if session.frameSignatureUnavailable {
                signatureUnavailableCard
            }
            MobileFrameSegmented(
                options: Self.signatureKinds.map { .init(value: $0, title: $0.displayName) },
                selection: signature.kind,
                accessibilityTitle: "签名类型",
                onSelect: { kind in
                    session.setFrameSignatureKind(kind)
                    if kind == .png, signature.png == nil {
                        activeSheet = .signature(.png)
                    }
                })
            .accessibilityIdentifier("frame-signature-kind")

            switch signature.kind {
            case .none:
                Text("未使用个人签名。选择「文字」或「PNG」添加。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
            case .text:
                textSignatureEditor
            case .png:
                pngSignatureEditor
            }

            if signature.effectiveKind != .none {
                placementControls
            }

            if signature.kind != .none {
                Button("从当前照片移除签名") {
                    session.resetFrameSignature()
                    session.clearFrameSignatureUnavailable()
                }
                .buttonStyle(MobileSecondaryButtonStyle())
                .accessibilityLabel("从当前照片移除签名")
            }
        }
    }

    /// Reads only the session's rendering flag — the panel never probes the
    /// signature file itself. A missing or corrupt referenced PNG means the
    /// frame would silently print no signature, so this offers both repairs
    /// inline: pick another signature, or remove it from this photo.
    private var signatureUnavailableCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                VStack(alignment: .leading, spacing: 3) {
                    Text("签名文件不可用")
                        .font(.system(size: 12, weight: .semibold))
                    Text("这张照片引用的 PNG 签名缺失或损坏，预览与导出不会自动印签。请重新选择签名，或从当前照片移除。")
                        .font(.system(size: 10))
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Color.orange)
            HStack(spacing: 9) {
                Button {
                    activeSheet = .signature(.png)
                } label: {
                    Text("重新选择")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(MobileTheme.background)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新选择签名")
                .accessibilityHint("打开签名选择，替换不可用的 PNG")
                .accessibilityIdentifier("frame-signature-reselect")

                Button {
                    session.resetFrameSignature()
                    session.clearFrameSignatureUnavailable()
                } label: {
                    Text("移除签名")
                        .font(.system(size: 11, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(MobileTheme.text)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.line))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除签名")
                .accessibilityHint("只清除当前照片的签名，不影响我的签名库")
                .accessibilityIdentifier("frame-signature-remove-unavailable")
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.45)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("frame-signature-unavailable")
    }

    private var textSignatureEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                TextField("输入文字签名", text: Binding(
                    get: { session.frameSignature().text },
                    set: { next in
                        let clipped = String(next.prefix(MobileSignatureLibraryEntry.maximumTextCharacters))
                        session.updateFrameSignature { $0.text = clipped }
                    }))
                    .font(.system(size: 13))
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.line))
                    .accessibilityLabel("文字签名内容")
                    .accessibilityValue(session.frameSignature().text)
                    .focused($signatureTextFocused)
                Text("\(session.frameSignature().text.count)/\(MobileSignatureLibraryEntry.maximumTextCharacters)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(MobileTheme.secondary)
                if signatureTextFocused {
                    Button {
                        signatureTextFocused = false
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(MobileTheme.accent)
                            .frame(width: 30, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("收起键盘")
                    .accessibilityIdentifier("frame-signature-keyboard-dismiss")
                }
            }
            HStack(spacing: 10) {
                Text("字体").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                Text(MobileSignatureFont.system.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MobileTheme.text.opacity(0.82))
                Spacer(minLength: 0)
            }
            .accessibilityLabel("签名字体：系统字体")
            HStack(spacing: 10) {
                Text("粗细").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(MobileSignatureWeight.allCases, id: \.self) { weight in
                            MobileFrameChip(title: weight.displayName, selected: signature.weight == weight) {
                                session.updateFrameSignature { $0.weight = weight }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityLabel("签名粗细")
            HStack(spacing: 10) {
                Text("颜色").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(MobileSignatureColor.presets.enumerated()), id: \.offset) { _, item in
                            MobileFrameChip(title: item.name, selected: signature.color == item.color) {
                                session.updateFrameSignature { $0.color = item.color }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityLabel("签名颜色")
            HStack(spacing: 10) {
                Button("存入我的签名…") { activeSheet = .signature(.text) }
                    .font(.system(size: 11))
                    .foregroundStyle(MobileTheme.accent)
                    .buttonStyle(.plain)
                    .accessibilityLabel("把文字签名存入我的签名")
                Button("从签名库选择…") { activeSheet = .signature(.text) }
                    .font(.system(size: 11))
                    .foregroundStyle(MobileTheme.accent)
                    .buttonStyle(.plain)
                    .accessibilityLabel("从我的签名中选择文字签名")
            }
        }
    }

    private var signaturePreviewKey: String {
        let placement = session.frameSignature()
        guard placement.kind == .png, let asset = placement.png else { return "" }
        return "\(asset.sha256)|\(placement.pngTint.rawValue)"
    }

    private func loadSignaturePreview() async {
        let key = signaturePreviewKey
        guard !key.isEmpty, let asset = session.frameSignature().png else {
            signaturePreview = nil
            return
        }
        let tint = session.frameSignature().pngTint
        let image = await session.signatureLibraryPreview(for: asset, background: .checkerboard, tint: tint)
        guard !Task.isCancelled, key == signaturePreviewKey else { return }
        signaturePreview = image
    }

    private var pngSignatureEditor: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let asset = signature.png {
                HStack(alignment: .top, spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7).fill(MobileTheme.background)
                        if let signaturePreview {
                            Image(decorative: signaturePreview, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(3)
                        } else {
                            ProgressView().controlSize(.mini).tint(MobileTheme.secondary)
                        }
                    }
                    .frame(width: 104, height: 66)
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(MobileTheme.line))
                    .accessibilityLabel("签名 PNG 预览，棋盘格底")
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight) px")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MobileTheme.secondary)
                        Text(trimmedInfo(asset))
                            .font(.system(size: 9))
                            .foregroundStyle(MobileTheme.secondary)
                        Button("替换或从签名库选择…") { activeSheet = .signature(.png) }
                            .font(.system(size: 10))
                            .foregroundStyle(MobileTheme.accent)
                            .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Text("着色").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    ForEach(Self.signatureTints, id: \.self) { tint in
                        MobileFrameChip(title: tint.displayName, selected: signature.pngTint == tint) {
                            session.updateFrameSignature { $0.pngTint = tint }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityLabel("PNG 着色")
                Toggle(isOn: Binding(get: { session.frameSignature().trimTransparentPadding },
                                     set: { next in session.updateFrameSignature { $0.trimTransparentPadding = next } })) {
                    Text("裁除透明外边").font(.system(size: 11))
                }
                .tint(MobileTheme.accent)
                .controlSize(.mini)
                .accessibilityLabel("裁除透明外边")
            } else {
                Text("还没有选择签名图片。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
                Button("选择 PNG 签名") { activeSheet = .signature(.png) }
                    .buttonStyle(MobileSecondaryButtonStyle())
                    .accessibilityLabel("选择 PNG 签名")
            }
        }
    }

    private func trimmedInfo(_ asset: MobileFrameSignatureAsset) -> String {
        if asset.visibleWidth < asset.pixelWidth || asset.visibleHeight < asset.pixelHeight {
            return "已记录可见区域 \(asset.visibleWidth) × \(asset.visibleHeight)"
        }
        return "原图完整保留"
    }

    private var placementControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("位置").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    .frame(width: 44, alignment: .leading)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(MobileSignatureAnchor.allCases, id: \.self) { anchor in
                            MobileFrameChip(title: anchor.displayName, selected: signature.anchor == anchor) {
                                session.updateFrameSignature { $0.anchor = anchor }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityLabel("签名位置")

            MobileAdjustmentSlider(title: "签名大小", value: percentBinding(\.widthPercent,
                                                                       range: signatureWidthRange),
                                   range: signatureWidthRange,
                                   defaultValue: Double(SignaturePlacement.defaultWidthPercent),
                                   decimals: 0, suffix: "%") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("签名大小")
            .accessibilityValue("\(signature.widthPercent)%")
            Text("默认 10%，范围 4%–18%。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            MobileAdjustmentSlider(title: "不透明度", value: percentBinding(\.opacityPercent,
                                                                      range: 10...100),
                                   range: 10...100, defaultValue: 100, decimals: 0, suffix: "%") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("签名不透明度")
            .accessibilityValue("\(signature.opacityPercent)%")

            MobileAdjustmentSlider(title: "水平微调", value: offsetBinding(\.offsetX),
                                   range: -100...100, defaultValue: 0, decimals: 0, suffix: "%") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("签名水平微调")
            .accessibilityValue("\(Int(signature.offsetX.rounded()))%")

            MobileAdjustmentSlider(title: "垂直微调", value: offsetBinding(\.offsetY),
                                   range: -100...100, defaultValue: 0, decimals: 0, suffix: "%") { editing in
                if editing { session.beginGesture() } else { session.endGesture() }
            }
            .accessibilityLabel("签名垂直微调")
            .accessibilityValue("\(Int(signature.offsetY.rounded()))%")

            if preset?.signatureReplacesAuthor == true {
                Toggle(isOn: Binding(get: { session.frameSignature().ownLine },
                                     set: { next in session.updateFrameSignature { $0.ownLine = next } })) {
                    Text("另起一行").font(.system(size: 11))
                }
                .tint(MobileTheme.accent)
                .controlSize(.mini)
                .accessibilityLabel("签名另起一行")
                .accessibilityHint("保留原署名，把个人签名放到下一行")
            }
        }
    }

    private func percentBinding(_ keyPath: WritableKeyPath<SignaturePlacement, Int>,
                                range: ClosedRange<Double>) -> Binding<Double> {
        Binding(get: { Double(session.frameSignature()[keyPath: keyPath]) },
                set: { raw in
                    let clipped = Int(min(max(raw, range.lowerBound), range.upperBound).rounded())
                    session.updateFrameSignature { $0[keyPath: keyPath] = clipped }
                })
    }

    private var signatureWidthRange: ClosedRange<Double> {
        Double(SignaturePlacement.widthRange.lowerBound)...Double(SignaturePlacement.widthRange.upperBound)
    }

    private func offsetBinding(_ keyPath: WritableKeyPath<SignaturePlacement, Double>) -> Binding<Double> {
        Binding(get: { session.frameSignature()[keyPath: keyPath] },
                set: { raw in session.updateFrameSignature { $0[keyPath: keyPath] = raw } })
    }

    // MARK: Acrylic backing

    private var acrylicSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("夹层底色")
            Text("透明夹层会先在这个底色上合成再保存，成品不输出透明通道；导入的签名 PNG 仍保留透明度。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(MobileAcrylicBacking.allCases, id: \.self) { backing in
                        MobileFrameChip(title: backing.displayName,
                                        selected: session.frameSettings?.acrylicBacking == backing) {
                            session.setAcrylicBacking(backing)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
            .accessibilityLabel("夹层底色")
        }
    }

    // MARK: Reset

    private var resetSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showsResetConfirmation = true
            } label: {
                Label("重置画框", systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(MobileSecondaryButtonStyle())
            .accessibilityLabel("重置画框")
            .accessibilityHint("清空当前照片的画框设置，保留签名库与片边")
            Text("只清空当前照片的装裱设置；片边、调色与我的签名库都不受影响。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Rows

    private func sectionTitle(_ title: String) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(MobileTheme.accent.opacity(0.65))
                .frame(width: 3, height: 12)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(MobileTheme.text)
            Rectangle().fill(MobileTheme.line).frame(height: 1)
        }
        .padding(.top, 6)
    }

    private func warningRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .medium))
            Text(message)
                .font(.system(size: 10))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .foregroundStyle(Color.orange)
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("提示：\(message)")
    }
}

// MARK: - Schematic preset preview

/// A small paper-mounted sketch of one preset built from the shared design
/// layout, with the current photo's thumbnail inside. Numbers come from the
/// model, never from a screenshot; fine material detail is left to the
/// compositor.
@MainActor
struct MobileFramePresetPreview: View {
    let preset: MobileFramePreset
    let photo: MobilePhoto?
    let marginPercent: Int
    var acrylic: MobileAcrylicBacking = .fallback

    private var design: MobileFrameDesignLayout {
        let photoDesign = MobileFrameDesignLayout.photoDesignSize(pixelWidth: photo?.width ?? 3,
                                                                  pixelHeight: photo?.height ?? 2)
        return MobileFrameDesignLayout.design(preset: preset,
                                              marginPercent: marginPercent,
                                              photoDesignSize: photoDesign)
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = design
            let canvasWidth = CGFloat(layout.canvasSize.width)
            let canvasHeight = CGFloat(layout.canvasSize.height)
            let scale = min(geometry.size.width / max(1, canvasWidth),
                            geometry.size.height / max(1, canvasHeight))
            let width = canvasWidth * scale
            let height = canvasHeight * scale
            let photoWidth = CGFloat(layout.photoRect.width) * scale
            let photoHeight = CGFloat(layout.photoRect.height) * scale
            let photoX = CGFloat(layout.photoRect.minX) * scale
            let photoY = CGFloat(layout.photoRect.minY) * scale
            ZStack(alignment: .topLeading) {
                Rectangle().fill(MobileFrameUI.backingColor(preset, acrylic: acrylic))
                if let photo {
                    PhotoThumbnail(url: photo.thumbnailURL)
                        .frame(width: photoWidth, height: photoHeight)
                        .offset(x: photoX, y: photoY)
                } else {
                    Rectangle()
                        .fill(MobileTheme.secondary.opacity(0.25))
                        .frame(width: photoWidth, height: photoHeight)
                        .offset(x: photoX, y: photoY)
                }
                if let rail = MobileFrameUI.railColor(preset.rail) {
                    Rectangle()
                        .strokeBorder(rail, lineWidth: max(1, CGFloat(preset.railWidth) * scale))
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Frame library sheet

/// The frame chooser follows the film library's reading pattern: the left rail
/// is a scannable list of frames, the right pane is the selected frame's guide.
/// Tapping a row only moves focus; applying the frame is one explicit action.
@MainActor
private struct MobileFrameLibrarySheet: View {
    let session: MobileSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var focusedID: String?
    @State private var group: MobileFrameGroup?
    @State private var focusesNone = false

    init(session: MobileSession) {
        self.session = session
        let initial = session.framePresetID ?? MobileFrameSettings.defaultPresetID
        _focusedID = State(initialValue: initial)
        _focusesNone = State(initialValue: !session.isPictureFrameEnabled)
    }

    private var visiblePresets: [MobileFramePreset] {
        if let group { return MobileFrameCatalog.presets(in: group) }
        return MobileFrameCatalog.all
    }

    private var focused: MobileFramePreset? {
        guard !focusesNone else { return nil }
        let all = visiblePresets
        if let focusedID, let match = all.first(where: { $0.id == focusedID }) { return match }
        return all.first
    }

    private var currentPhoto: MobilePhoto? { session.currentPhoto }
    private var isApplied: Bool {
        if focusesNone { return !session.isPictureFrameEnabled }
        guard let focused else { return false }
        return session.isPictureFrameEnabled && session.framePresetID == focused.id
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                categoryBar
                if visiblePresets.isEmpty {
                    ContentUnavailableView {
                        Label("没有画框", systemImage: "rectangle.on.rectangle")
                    } description: {
                        Text("换一个分类看看。")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    GeometryReader { geometry in
                        let listWidth = listWidth(in: geometry.size.width)
                        HStack(spacing: 0) {
                            frameList
                                .frame(width: listWidth)
                            Rectangle().fill(MobileTheme.line).frame(width: 1)
                            frameDetail(focused: focused, width: geometry.size.width - listWidth - 1)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            }
            .background(MobileTheme.background)
            .foregroundStyle(MobileTheme.text)
            .navigationTitle("画框库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭画框库", systemImage: "xmark") { dismiss() }
                        .font(.system(size: 14, weight: .medium))
                        .accessibilityIdentifier("frame-library-close")
                }
            }
        }
        .tint(MobileTheme.accent)
        .sensoryFeedback(.selection, trigger: focusedID)
        .onChange(of: group) { _, _ in
            if focusesNone {
                focusesNone = false
                focusedID = visiblePresets.first?.id
            } else if let first = visiblePresets.first,
                      !visiblePresets.contains(where: { $0.id == focusedID }) {
                focusedID = first.id
            }
        }
    }

    // MARK: Left rail

    private var categoryBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    MobileFrameChip(title: "全部", selected: group == nil) { group = nil }
                        .id("all")
                        .accessibilityIdentifier("frame-library-category-all")
                    ForEach(MobileFrameGroup.allCases) { item in
                        MobileFrameChip(title: item.displayName, selected: group == item) { group = item }
                            .id(item.rawValue)
                            .accessibilityIdentifier("frame-library-category-" + item.rawValue)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            .scrollIndicators(.hidden)
            .onChange(of: group) { _, next in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    proxy.scrollTo(next?.rawValue ?? "all", anchor: .center)
                }
            }
            .accessibilityIdentifier("frame-library-categories")
        }
        .background(MobileTheme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(MobileTheme.line).frame(height: 1) }
    }

    private var frameList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("\(visiblePresets.count) 款画框")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MobileTheme.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        noneRow
                        Rectangle().fill(MobileTheme.line)
                            .frame(height: 1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                        ForEach(MobileFrameGroup.allCases) { item in
                            let rows = MobileFrameCatalog.presets(in: item)
                            let filtered = group == nil || group == item
                            if filtered, !rows.isEmpty {
                                HStack(spacing: 5) {
                                    Text(item.displayName)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(MobileTheme.secondary)
                                    Text(String(rows.count))
                                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                                        .foregroundStyle(MobileTheme.secondary.opacity(0.7))
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 7)
                                .padding(.top, 9)
                                .padding(.bottom, 2)
                                ForEach(rows) { preset in
                                    frameRow(preset).id(preset.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 16)
                }
                .scrollIndicators(.hidden)
                .accessibilityIdentifier("frame-library-list")
                .task { scroll(proxy, to: focusedID) }
                .onChange(of: focusedID) { _, next in scroll(proxy, to: next) }
            }
        }
    }

    private var noneRow: some View {
        let focused = focusesNone
        let selected = !session.isPictureFrameEnabled
        return Button {
            focusesNone = true
            focusedID = nil
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(MobileTheme.background)
                    Image(systemName: "rectangle.dashed")
                        .font(.system(size: 14, weight: .light))
                        .foregroundStyle(focused ? MobileTheme.accent : MobileTheme.secondary)
                }
                .frame(width: 42, height: 34)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(MobileTheme.line))

                VStack(alignment: .leading, spacing: 2) {
                    Text("无")
                        .font(.system(size: 10.5, weight: focused ? .semibold : .regular))
                        .foregroundStyle(focused ? MobileTheme.accent : MobileTheme.text)
                    Text("不添加画框")
                        .font(.system(size: 8))
                        .foregroundStyle(MobileTheme.secondary)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MobileTheme.accent)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(focused ? MobileTheme.accent.opacity(0.11) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? MobileTheme.accent.opacity(0.3) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("frame-library-none")
        .accessibilityLabel("无画框，不添加装裱")
        .accessibilityValue(selected ? "当前无画框" : "无画框")
        .accessibilityAddTraits(focused ? [.isSelected] : [])
    }

    private func frameRow(_ preset: MobileFramePreset) -> some View {
        let focused = preset.id == focusedID
        let selected = session.isPictureFrameEnabled && session.framePresetID == preset.id
        return Button {
            focusesNone = false
            focusedID = preset.id
        } label: {
            HStack(spacing: 8) {
                MobileFramePresetPreview(preset: preset, photo: currentPhoto,
                                         marginPercent: session.frameMargin(for: preset.id))
                    .frame(width: 42, height: 34)
                    .background(MobileTheme.background, in: RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(MobileTheme.line))

                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.name)
                        .font(.system(size: 10.5, weight: focused ? .semibold : .regular))
                        .foregroundStyle(focused ? MobileTheme.accent : MobileTheme.text)
                        .lineLimit(1)
                    Text(preset.group.displayName)
                        .font(.system(size: 8))
                        .foregroundStyle(MobileTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(MobileTheme.accent)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(focused ? MobileTheme.accent.opacity(0.11) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused ? MobileTheme.accent.opacity(0.3) : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("frame-library-" + preset.id)
        .accessibilityLabel("\(MobileFrameUI.presetTitle(preset))，\(preset.group.displayName)")
        .accessibilityValue(selected ? "当前画框" : (focused ? "正在查看介绍" : "画框"))
        .accessibilityAddTraits(focused ? [.isSelected] : [])
    }

    // MARK: Right pane

    @ViewBuilder
    private func noneDetail(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 6) {
                        Text("不添加画框")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(MobileTheme.accent)
                        Text("NO FRAME")
                            .font(.system(size: 8, weight: .medium, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(MobileTheme.secondary)
                        Spacer(minLength: 0)
                        if !session.isPictureFrameEnabled {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark.circle.fill").font(.system(size: 9))
                                Text("当前无画框").font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(MobileTheme.accent)
                        }
                    }

                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(MobileTheme.background)
                        if let currentPhoto {
                            PhotoThumbnail(url: currentPhoto.thumbnailURL, contentMode: .fit)
                                .padding(10)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 28, weight: .light))
                                .foregroundStyle(MobileTheme.secondary.opacity(0.6))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: min(300, max(210, width * 1.08)))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileTheme.line))
                    .accessibilityIdentifier("frame-library-none-preview")

                    VStack(alignment: .leading, spacing: 5) {
                        Text("无")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(MobileTheme.text)
                        Text("No Frame")
                            .font(.system(size: 11))
                            .foregroundStyle(MobileTheme.secondary)
                    }

                    Text("照片保持显影、调色与裁剪后的原样，不叠加画框、卡纸、题签、印泥或个人签名。选择任意画框即可重新添加装裱。")
                        .font(.system(size: 13))
                        .lineSpacing(4)
                        .foregroundStyle(MobileTheme.text.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    Rectangle().fill(MobileTheme.line).frame(height: 1)

                    VStack(alignment: .leading, spacing: 7) {
                        detailLine("装裱", "无")
                        detailLine("题签", "无")
                        detailLine("输出", "照片原样")
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, width > 420 ? 22 : 14)
                .padding(.top, 16)
                .padding(.bottom, 18)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityIdentifier("frame-library-none-scroll")
            actionBar(width: width)
        }
        .background(MobileTheme.surface.opacity(0.55))
    }

    @ViewBuilder
    private func frameDetail(focused: MobileFramePreset?, width: CGFloat) -> some View {
        if focusesNone {
            noneDetail(width: width)
        } else if let focused {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 6) {
                            Text(focused.group.displayName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(MobileTheme.accent)
                            Text(focused.englishName.uppercased())
                                .font(.system(size: 8, weight: .medium, design: .monospaced))
                                .tracking(0.6)
                                .foregroundStyle(MobileTheme.secondary)
                            Spacer(minLength: 0)
                            if isApplied {
                                HStack(spacing: 3) {
                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 9))
                                    Text("当前画框").font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(MobileTheme.accent)
                            }
                        }

                        MobileFrameFullPreview(preset: focused, photo: currentPhoto,
                                               marginPercent: session.frameMargin(for: focused.id))
                            .frame(maxWidth: .infinity)
                            .frame(height: min(330, max(230, width * 1.2)))
                            .padding(10)
                            .background(MobileTheme.background, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileTheme.line))
                            .accessibilityIdentifier("frame-library-full-preview")

                        VStack(alignment: .leading, spacing: 5) {
                            Text(focused.name)
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(MobileTheme.text)
                            Text(focused.englishName)
                                .font(.system(size: 11))
                                .foregroundStyle(MobileTheme.secondary)
                        }

                        Text(focused.note)
                            .font(.system(size: 13))
                            .lineSpacing(4)
                            .foregroundStyle(MobileTheme.text.opacity(0.9))
                            .fixedSize(horizontal: false, vertical: true)

                        Rectangle().fill(MobileTheme.line).frame(height: 1)

                        VStack(alignment: .leading, spacing: 7) {
                            detailLine("材质", focused.material)
                            detailLine("装裱", focused.mount)
                            detailLine("结构", focused.annotations.joined(separator: "、"))
                        }

                        Text("画框在显影和裁剪完成后添加，不会裁掉照片。")
                            .font(.system(size: 10))
                            .foregroundStyle(MobileTheme.secondary.opacity(0.8))
                            .padding(.top, 2)
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, width > 420 ? 22 : 14)
                    .padding(.top, 16)
                    .padding(.bottom, 18)
                }
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("frame-library-detail-scroll")

                actionBar(width: width)
            }
            .background(MobileTheme.surface.opacity(0.55))
        } else {
            ContentUnavailableView {
                Label("没有画框", systemImage: "rectangle.on.rectangle")
            } description: {
                Text("换一个分类看看。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func actionBar(width: CGFloat) -> some View {
        let noneSelected = focusesNone
        let applied = noneSelected
            ? !session.isPictureFrameEnabled
            : (session.isPictureFrameEnabled && focused != nil && session.framePresetID == focused?.id)
        let title: String
        let icon: String
        if noneSelected {
            title = applied ? "当前：无画框" : "不添加画框"
            icon = applied ? "checkmark.circle.fill" : "rectangle.dashed"
        } else if focused != nil {
            title = applied ? "继续编辑这款画框" : "使用这款画框"
            icon = applied ? "checkmark.circle.fill" : "rectangle.inset.filled"
        } else {
            title = "选择画框"
            icon = "rectangle.inset.filled"
        }
        return VStack(spacing: 0) {
            Rectangle().fill(MobileTheme.line).frame(height: 1)
            Button {
                if noneSelected {
                    if session.isPictureFrameEnabled {
                        session.setPictureFrameEnabled(false)
                    }
                } else if let focused, !applied {
                    session.selectFramePreset(focused.id)
                }
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(MobileTheme.background)
                .frame(maxWidth: .infinity, minHeight: verticalSizeClass == .compact ? 38 : 44)
                .background(MobileTheme.accent, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(RoundedRectangle(cornerRadius: 11))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("frame-library-apply")
            .accessibilityLabel(title)
            .padding(.horizontal, width > 420 ? 22 : 14)
            .padding(.top, 9)
            .padding(.bottom, verticalSizeClass == .compact ? 7 : 10)
        }
        .background(MobileTheme.surface)
    }

    private func detailLine(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(key)
                .font(.system(size: 10))
                .foregroundStyle(MobileTheme.secondary)
                .frame(width: 28, alignment: .leading)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 10))
                .foregroundStyle(MobileTheme.text.opacity(0.84))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func listWidth(in width: CGFloat) -> CGFloat {
        // The left rail needs enough room for four-character frame names plus
        // the number; the detail pane still gets the larger share.
        let minimum: CGFloat = horizontalSizeClass == .regular ? 200 : 160
        let maximum: CGFloat = horizontalSizeClass == .regular ? 300
            : (verticalSizeClass == .compact ? 230 : 210)
        let ratio: CGFloat = verticalSizeClass == .compact ? 0.32 : 0.38
        return min(max(width * ratio, minimum), maximum)
    }

    private func scroll(_ proxy: ScrollViewProxy, to id: String?) {
        guard let id else { return }
        if reduceMotion { proxy.scrollTo(id, anchor: .center) }
        else { withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(id, anchor: .center) } }
    }
}

// MARK: - Full rendered frame preview

/// The frame-library detail preview is not a schematic: it builds the same
/// composition plan the editor uses and paints the real material, typography,
/// seal and decorations with MobileFrameCompositor, then places the current
/// photo's thumbnail inside the mount. That makes the right pane match what
/// 「使用这款画框」 actually renders.
@MainActor
private struct MobileFrameFullPreview: View {
    let preset: MobileFramePreset
    let photo: MobilePhoto?
    let marginPercent: Int

    @State private var image: CGImage?
    @State private var failed = false

    private var renderKey: String {
        let photoKey = photo.map { "\($0.id.uuidString)|\($0.width)x\($0.height)" } ?? "no-photo"
        return "\(preset.id)|\(photoKey)|\(marginPercent)"
    }

    private var dimensions: (width: Int, height: Int) {
        let aspect = photo.map { Double($0.width) / Double(max(1, $0.height)) } ?? 1.5
        let longEdge = 1000
        if aspect >= 1 {
            return (longEdge, max(1, Int(Double(longEdge) / aspect)))
        }
        return (max(1, Int(Double(longEdge) * aspect)), longEdge)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(MobileTheme.background)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .padding(6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("画框完整渲染预览：\(MobileFrameUI.presetTitle(preset))")
            } else if failed {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .light))
                    Text("画框预览暂不可用")
                        .font(.system(size: 10))
                }
                .foregroundStyle(MobileTheme.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(MobileTheme.secondary)
            }
        }
        .task(id: renderKey) { await render() }
    }

    private func render() async {
        failed = false
        let size = dimensions
        let sourceImage = photo.flatMap { loadThumbnail($0.thumbnailURL) }
        guard !Task.isCancelled else { return }

        let settings = MobileFrameCataloguePreview.settings(base: photo?.edit.pictureFrame,
                                                           preset: preset,
                                                           marginPercent: marginPercent,
                                                           defaultYear: photo.map { MobileFrameYear.text(capturedAt: $0.capturedAt, addedAt: $0.addedAt) })

        guard let plan = MobileFramePlanBuilder.plan(settings: settings,
                                                     photoPixelWidth: size.width,
                                                     photoPixelHeight: size.height,
                                                     signatureAvailable: false,
                                                     defaultYear: photo.map { MobileFrameYear.text(capturedAt: $0.capturedAt, addedAt: $0.addedAt) }) else {
            image = nil
            failed = true
            return
        }
        let pixel = MobileFramePixelLayout(design: plan.design,
                                           photoWidth: size.width, photoHeight: size.height)
        guard let context = MobileFrameCompositor.makeContext(width: pixel.canvasWidth,
                                                              height: pixel.canvasHeight,
                                                              sixteenBit: false) else {
            image = nil
            failed = true
            return
        }
        MobileFrameCompositor.drawDecorations(plan: plan, pixel: pixel,
                                              signatureImage: nil, in: context,
                                              rowRange: 0..<pixel.canvasHeight)
        if let sourceImage {
            MobileFrameCompositor.drawInnerImage(image: sourceImage, plan: plan,
                                                 pixel: pixel, in: context)
        }
        guard !Task.isCancelled, let rendered = context.makeImage() else {
            if !Task.isCancelled {
                image = nil
                failed = true
            }
            return
        }
        image = rendered
    }

    private func loadThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

// MARK: - Full rendered plan preview

/// Renders an already-resolved composition plan with the same CPU compositor
/// used for thumbnails and export. The caption/seal editors use this instead of
/// the schematic SwiftUI preview so their typography and placement are the
/// actual rendered result.
@MainActor
struct MobileFrameRenderedPlanPreview: View {
    let plan: MobileFrameCompositionPlan
    let photo: MobilePhoto?
    let photoPixelWidth: Int
    let photoPixelHeight: Int
    let cacheKey: String

    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(MobileTheme.background)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("完整排版预览")
            } else if failed {
                VStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 18, weight: .light))
                    Text("排版预览暂不可用")
                        .font(.system(size: 10))
                }
                .foregroundStyle(MobileTheme.secondary)
            } else {
                ProgressView().controlSize(.small).tint(MobileTheme.secondary)
            }
        }
        .task(id: cacheKey) {
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            render()
        }
    }

    private func render() {
        failed = false
        let sourceImage = photo.flatMap { loadThumbnail($0.thumbnailURL) }
        let pixel = MobileFramePixelLayout(design: plan.design,
                                           photoWidth: photoPixelWidth,
                                           photoHeight: photoPixelHeight)
        guard let context = MobileFrameCompositor.makeContext(width: pixel.canvasWidth,
                                                              height: pixel.canvasHeight,
                                                              sixteenBit: false) else {
            image = nil
            failed = true
            return
        }
        MobileFrameCompositor.drawDecorations(plan: plan, pixel: pixel,
                                              signatureImage: nil, in: context,
                                              rowRange: 0..<pixel.canvasHeight)
        if let sourceImage {
            MobileFrameCompositor.drawInnerImage(image: sourceImage, plan: plan,
                                                 pixel: pixel, in: context)
        }
        guard let rendered = context.makeImage() else {
            image = nil
            failed = true
            return
        }
        image = rendered
    }

    private func loadThumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
