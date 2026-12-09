import SwiftUI
import CoreGraphics

// MARK: - Caption editing sheet

/// One caption field, edited as a local draft. Typing only re-lays out the
/// visible preview; 「完成」 commits through the session's frame facade exactly
/// once, and 取消 (or the interactive dismiss) throws the draft away. A sheet
/// opened for one photo can therefore never write into the next one.
@MainActor
struct MobileFrameTextSheet: View {
    let session: MobileSession
    let field: MobileFrameTextField

    @Environment(\.dismiss) private var dismiss
    @State private var sealPreset: SealDesign.Style
    @State private var stamps: [SealDesign.Style: MobileSealRenderer.Stamp] = [:]
    @State private var renderedText = ""
    @State private var sealFailure: String?
    @State private var draftText: String
    @FocusState private var isEditing: Bool
    /// The value the sheet opened with, so an untouched year field can use the
    /// session's one-shot captured-year insert.
    private let initialDraft: String

    init(session: MobileSession, field: MobileFrameTextField) {
        self.session = session
        self.field = field
        _sealPreset = State(initialValue: session.frameSettings?.sealPreset ?? .long)
        let storedOverride = session.frameTextOverride(field)
        let template = session.frameTemplateText(field)
        let initial: String
        switch storedOverride.mode {
        case .custom: initial = storedOverride.value
        case .hidden, .inherit: initial = field == .sealText && session.frameSettings?.sealPreset == nil ? "影" : template
        }
        initialDraft = initial
        _draftText = State(initialValue: initial)
    }

    private var storedOverride: MobileFrameTextOverride { session.frameTextOverride(field) }

    private var templateText: String {
        session.frameTemplateText(field)
    }

    /// A reduced-size but proportionally identical photo raster size for the
    /// live preview. The plan's design geometry is resolution independent, so
    /// text and seal positions are the same as the full export.
    private var previewDimensions: (width: Int, height: Int) {
        guard let photo = session.currentPhoto else { return (3, 2) }
        let geometry = MobileGeometry.plan(width: photo.width, height: photo.height,
                                           edit: photo.edit, longEdge: 2048)
        let aspect = Double(geometry.width) / Double(max(1, geometry.height))
        let longEdge = 1000
        if aspect >= 1 {
            return (longEdge, max(1, Int(Double(longEdge) / aspect)))
        }
        return (max(1, Int(Double(longEdge) * aspect)), longEdge)
    }

    /// Draft layout: the current photo with the draft value substituted for
    /// this field. Uses the same resolver as preview and export, so a trial
    /// layout never writes to disk and never disagrees with the result.
    private var draftPlan: MobileFrameCompositionPlan? {
        guard let photo = session.currentPhoto, let preset = session.framePreset else { return nil }
        var settings = photo.edit.pictureFrame ?? MobileFrameSettings()
        settings.enabled = true
        if field == .sealText { settings.sealPreset = sealPreset }
        settings.setText(MobileFrameTextOverride(mode: .custom, value: draftText),
                         for: field, presetID: preset.id)
        settings.clamp()
        let size = previewDimensions
        return MobileFramePlanBuilder.plan(settings: settings,
                                           photoPixelWidth: size.width,
                                           photoPixelHeight: size.height,
                                           signatureAvailable: !session.frameSignatureUnavailable,
                                           defaultYear: MobileFrameYear.text(capturedAt: photo.capturedAt, addedAt: photo.addedAt))
    }

    /// Over-length and unplaceable warnings for this field: the committed plan
    /// from the session plus the live draft.
    private var warnings: [MobileFrameTextWarning] {
        var result: [MobileFrameTextWarning] = []
        if let plan = draftPlan {
            result += plan.warnings.filter { $0.field == field }
        }
        for warning in session.frameWarnings()
        where warning.field == field && !result.contains(warning) {
            result.append(warning)
        }
        return result
    }

    private var exceedsLimit: Bool { draftText.count > field.maximumCharacters }

    private var canCommit: Bool {
        !exceedsLimit && (field != .sealText || (renderedText == draftText && stamps[sealPreset] != nil))
    }

    private var stateText: String {
        switch storedOverride.mode {
        case .custom: "当前为自定义文字"
        case .hidden: "当前已隐藏"
        case .inherit: templateText.isEmpty ? "当前未填写" : "当前沿用模板文字"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MobileSheetHeading(title: field == .sealText ? "制作印章" : "编辑题签 · \(field.displayName)")
                    Text(stateText)
                        .font(.system(size: 10))
                        .foregroundStyle(MobileTheme.secondary)

                    if field == .sealText {
                        input
                        sealChoices
                        preview
                    } else {
                        preview
                        input
                    }
                    if !warnings.isEmpty || exceedsLimit {
                        warningList
                    }
                    modeActions
                }
                .padding(20)
            }
            .background(MobileTheme.surface)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", systemImage: "xmark") { dismiss() }
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityLabel("取消题签编辑")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { commit() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(canCommit ? MobileTheme.accent : MobileTheme.secondary)
                        .disabled(!canCommit)
                        .accessibilityLabel("完成题签编辑")
                        .accessibilityValue(canCommit ? "" : "请检查输入或等待预览")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { MobileKeyboard.dismiss() }
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityIdentifier("frame-text-keyboard-dismiss")
                }
            }
        }
        .presentationDetents([.large])
        .mobileSheetAppearance()
        .accessibilityIdentifier("frame-text-sheet")
        .task {
            // Let the sheet presentation settle before raising the keyboard.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            isEditing = true
        }
    }

    // MARK: Preview

    private var preview: some View {
        let size = previewDimensions
        return ZStack {
            RoundedRectangle(cornerRadius: 12).fill(MobileTheme.background)
            if let plan = draftPlan {
                MobileFrameRenderedPlanPreview(plan: plan,
                                               photo: session.currentPhoto,
                                               photoPixelWidth: size.width,
                                               photoPixelHeight: size.height,
                                               cacheKey: "\(field.rawValue)|\(draftText)|\(sealPreset.rawValue)|\(session.currentPhoto?.id.uuidString ?? "none")")
                    .padding(10)
                    .accessibilityIdentifier("frame-text-rendered-preview")
            } else {
                Text("开启画框后可预览题签排版。")
                    .font(.system(size: 11))
                    .foregroundStyle(MobileTheme.secondary)
            }
        }
        .frame(height: 330)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MobileTheme.line))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("frame-text-rendered-preview")
        .accessibilityLabel("完整排版预览")
        .accessibilityValue(warnings.isEmpty ? "无排版警告" : warnings.map(\.message).joined(separator: "；"))
    }

    // MARK: Input

    private var input: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(field.displayName).font(.system(size: 11))
                Spacer(minLength: 4)
                Text("\(draftText.count)/\(field.maximumCharacters)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(exceedsLimit ? Color.orange : MobileTheme.secondary)
                    .accessibilityLabel("字符数")
                    .accessibilityValue("\(draftText.count) 字，上限 \(field.maximumCharacters)")
            }
            TextField(field.placeholder, text: $draftText)
                .font(.system(size: 15))
                .textFieldStyle(.plain)
                .lineLimit(1)
                .submitLabel(.done)
                .focused($isEditing)
                .onSubmit { if canCommit { commit() } }
                .padding(.horizontal, 11)
                .frame(minHeight: 42)
                .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(exceedsLimit ? Color.orange.opacity(0.7) : MobileTheme.line))
                .accessibilityLabel("\(field.displayName)文字")
                .accessibilityValue(draftText.isEmpty ? "无文字" : draftText)
                .accessibilityHint(field == .sealText
                    ? "仅限中文，\(field.maximumCharacters) 字以内，自动排版"
                    : "单行输入；\(field.maximumCharacters) 字以内")
                .accessibilityIdentifier("frame-text-field")
            Text(field == .sealText
                 ? "输入一至六个汉字，按从右至左、从上至下的顺序排印。"
                 : "单行输入。清空后保持为空，不会自动填回默认文字。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sealChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ForEach(SealDesign.Style.allCases, id: \.self) { style in
                    Button { sealPreset = style } label: {
                        VStack(spacing: 6) {
                            Group {
                                if renderedText == draftText, let stamp = stamps[style] {
                                    Image(decorative: stamp.image, scale: 1).resizable().scaledToFit()
                                } else { Color.clear }
                            }.frame(height: 82)
                            Text(style.title).font(.caption).foregroundStyle(Color.black)
                        }
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .background(Color(red: 0.95, green: 0.93, blue: 0.89), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(sealPreset == style ? MobileTheme.accent : Color.clear, lineWidth: 3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(sealPreset == style ? .isSelected : [])
                }
            }
            if let sealFailure {
                Text(sealFailure).foregroundStyle(Color.orange)
            } else if renderedText == draftText, stamps[sealPreset]?.usesKai == true {
                Text("篆书字体缺字，整枚印章已改用霞鹜文楷。")
            }
        }
        .font(.caption)
        .task(id: draftText) {
            let text = draftText
            sealFailure = nil
            guard !text.isEmpty, MobileSealText.sanitize(text) == text else {
                sealFailure = "请填写一至六个汉字，不含空格或标点。"
                return
            }
            do {
                try await Task.sleep(for: .milliseconds(160))
                let results = try await Self.renderStamps(text)
                try Task.checkCancellation()
                stamps = results
                renderedText = text
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { sealFailure = "无法生成印章，请更换印文。" }
            }
        }
    }

    private nonisolated static func renderStamps(_ text: String) async throws -> [SealDesign.Style: MobileSealRenderer.Stamp] {
        var results: [SealDesign.Style: MobileSealRenderer.Stamp] = [:]
        for style in SealDesign.Style.allCases {
            try Task.checkCancellation()
            results[style] = try MobileSealRenderer.shared.stamp(text, style)
        }
        return results
    }

    // MARK: Warnings

    private var warningList: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                warningLine(warning.message)
            }
            if exceedsLimit {
                warningLine("\(field.displayName)最多 \(field.maximumCharacters) 字（当前 \(draftText.count) 字），请缩短后再完成。")
            }
        }
    }

    private func warningLine(_ message: String) -> some View {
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
        .accessibilityLabel("警告：\(message)")
    }

    // MARK: Field actions

    private var modeActions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("字段状态").font(.system(size: 11, weight: .medium))
            HStack(spacing: 9) {
                actionButton("隐藏", enabled: storedOverride.mode != .hidden) { hide() }
                actionButton("沿用模板", enabled: storedOverride.mode != .inherit) { inheritTemplate() }
            }
            HStack(spacing: 9) {
                actionButton("恢复本款默认文字", enabled: storedOverride.mode != .inherit) { restoreTemplate() }
                if field == .year {
                    actionButton("插入拍摄年份",
                                 enabled: session.frameCapturedYearText != nil) { insertYear() }
                }
            }
            if field == .year, session.frameCapturedYearText == nil {
                Text("此照片没有可用的日期，无法插入。")
                    .font(.system(size: 9))
                    .foregroundStyle(MobileTheme.secondary)
            }
        }
    }

    private func actionButton(_ title: String, enabled: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(enabled ? MobileTheme.text : MobileTheme.secondary)
                .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MobileTheme.line))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(title)
    }

    // MARK: Commit semantics

    private func commit() {
        guard canCommit else { return }
        let value = MobileFrameTextOverride.sanitized(draftText, for: field)
        if field == .sealText {
            if value != initialDraft || session.frameSettings?.sealPreset != sealPreset || storedOverride.mode == .hidden {
                session.commitFrameText(field, text: value, sealPreset: sealPreset)
            }
            dismiss()
            return
        }
        let current = session.frameTextOverride(field)
        // An untouched draft keeps the field's stored mode instead of turning
        // an inherited template string into a user copy.
        if current.mode == .custom, value == current.value {
            dismiss()
            return
        }
        if current.mode == .inherit, value == templateText {
            dismiss()
            return
        }
        session.commitFrameText(field, text: value)
        dismiss()
    }

    private func hide() {
        session.setFrameTextMode(field, mode: .hidden)
        dismiss()
    }

    private func inheritTemplate() {
        session.setFrameTextMode(field, mode: .inherit)
        dismiss()
    }

    private func restoreTemplate() {
        session.resetFrameText(field)
        dismiss()
    }

    private func insertYear() {
        guard let year = session.frameCapturedYearText else { return }
        if draftText == initialDraft, storedOverride.mode != .hidden {
            // No pending draft edit: the documented one-shot insert stores the
            // capture year as a literal value and finishes this field.
            session.insertFrameCapturedYear(into: field)
            dismiss()
            return
        }
        draftText = year
        isEditing = true
    }
}

private struct MobileSealPreview: View {
    let text: String
    let preset: SealDesign.Style
    @State private var image: CGImage?

    var body: some View {
        Color.clear.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }
        .task(id: preset.rawValue + text) {
            image = nil
            do {
                try await Task.sleep(for: .milliseconds(170))
                let result = try await Self.load(text, preset)
                try Task.checkCancellation()
                image = result
            } catch { return }
        }
    }

    private nonisolated static func load(_ text: String, _ preset: SealDesign.Style) async throws -> CGImage {
        try MobileSealRenderer.shared.stamp(text, preset).image
    }
}
