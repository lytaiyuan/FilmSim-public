import SwiftUI

@MainActor
struct CopySettingsSheet: View {
    let photo: MobilePhoto?
    let onCopy: (MobileCopySelection) -> Void
    @State private var groups = EditGroup.defaults
    @State private var frameStyle = false
    @State private var frameText = false
    @State private var signature = false
    @Environment(\.dismiss) private var dismiss

    private var selection: MobileCopySelection {
        MobileCopySelection(groups: groups, frameStyle: frameStyle,
                            frameText: frameText, signature: signature)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    MobileSheetHeading(title: "复制设置")
                    if let photo {
                        HStack(spacing: 13) {
                            PhotoThumbnail(url: photo.thumbnailURL).frame(width: 44, height: 53).clipShape(RoundedRectangle(cornerRadius: 5))
                            Text(photo.filename).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer()
                        }
                        .padding(12).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 10))
                    }
                    groupSection("显影前", values: [.film, .input, .print, .edge, .date])
                    groupSection("显影后", values: [.light, .color, .curves, .crop, .effects])
                    mountSection
                    Button { onCopy(selection) } label: {
                        Text("复制 \(selection.count) 项设置")
                    }
                    .buttonStyle(MobilePrimaryButtonStyle()).disabled(selection.isEmpty)
                }
                .padding(23)
            }
            .background(MobileTheme.surface)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: "xmark") { dismiss() }.font(.system(size: 12)).foregroundStyle(MobileTheme.secondary) }
            }
        }
        .presentationDetents([.large]).mobileSheetAppearance()
    }

    private var mountSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("装裱").font(.system(size: 10, weight: .semibold)).foregroundStyle(MobileTheme.secondary)
            ForEach([("样式与留白", $frameStyle), ("题签文字", $frameText),
                     ("个人签名", $signature)], id: \.0) { title, binding in
                Button {
                    binding.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: binding.wrappedValue ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .light))
                        Text(title).font(.system(size: 12))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(binding.wrappedValue ? MobileTheme.accent : MobileTheme.secondary)
                    .padding(13).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(binding.wrappedValue ? MobileTheme.accent.opacity(0.4) : .clear))
                }
                .accessibilityAddTraits(binding.wrappedValue ? .isSelected : [])
            }
        }
    }

    private func groupSection(_ title: String, values: [EditGroup]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(MobileTheme.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                ForEach(values) { group in
                    Button {
                        if groups.contains(group) { groups.remove(group) } else { groups.insert(group) }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: groups.contains(group) ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 17, weight: .light))
                            Text(group.displayName).font(.system(size: 12))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(groups.contains(group) ? MobileTheme.accent : MobileTheme.secondary)
                        .padding(13).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(groups.contains(group) ? MobileTheme.accent.opacity(0.4) : .clear))
                    }
                    .accessibilityAddTraits(groups.contains(group) ? .isSelected : [])
                }
            }
        }
    }
}

@MainActor
struct ExportOptionsSheet: View {
    let count: Int
    let originalLabel: String
    /// How many selected photos currently carry an active mount. The size cap
    /// applies to the finished framed canvas, so the note must be visible.
    private let framedCount: Int
    private let maxPixelCount: Int?
    private let sourceLongEdge: Int?
    private let physicalMemory: UInt64
    private let availableMemory: UInt64?
    private let limitFullResolutionDuration: Bool
    let onExport: (MobileExportOptions) -> Void
    let onExportOriginal: () -> Void
    private let preferences: MobileExportPreferences
    @State private var options: MobileExportOptions
    @State private var qualityDraft: MobileExportQualityDraft
    @Environment(\.dismiss) private var dismiss

    init(count: Int, originalLabel: String, framedCount: Int = 0,
         preferences: MobileExportPreferences = MobileExportPreferences(),
         maxPixelCount: Int? = nil, sourceLongEdge: Int? = nil,
         physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
         availableMemory: UInt64? = nil,
         limitsFullResolutionDuration: Bool? = nil,
         onExport: @escaping (MobileExportOptions) -> Void,
         onExportOriginal: @escaping () -> Void) {
        self.count = count
        self.originalLabel = originalLabel
        self.framedCount = max(0, framedCount)
        self.preferences = preferences
        self.maxPixelCount = maxPixelCount
        self.sourceLongEdge = sourceLongEdge
        self.physicalMemory = physicalMemory
        self.availableMemory = availableMemory
        self.limitFullResolutionDuration = limitsFullResolutionDuration ?? preferences.limitsFullResolutionDuration
        self.onExport = onExport
        self.onExportOriginal = onExportOriginal
        _qualityDraft = State(initialValue: MobileExportQualityDraft(preferences: preferences))
        // The default is chosen once, for the selection and this device. A full
        // resolution default whose single photo would take over a minute is not
        // something the user should discover after pressing Export; a batch may
        // legitimately total longer.
        let full = MobileExportDurationPolicy.estimate(
            maxPixelCount: maxPixelCount, sourceLongEdge: sourceLongEdge, longEdge: nil,
            count: count, physicalMemory: physicalMemory, availableMemory: availableMemory)
        var initial = MobileExportOptions()
        if limitFullResolutionDuration, let recommended = full.recommendedLongEdge {
            initial.longEdge = recommended
        }
        _options = State(initialValue: initial)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    MobileSheetHeading(title: "导出照片")
                    optionSection("文件格式") {
                        HStack(spacing: 8) {
                            ForEach(MobileExportFormat.allCases) { format in
                                Button {
                                    options.format = format
                                    options.bitDepth = format == .tiff ? 16 : 8
                                    if format == .heif && options.colorSpace == .proPhoto { options.colorSpace = .displayP3 }
                                } label: {
                                    Text(format.displayName).font(.system(size: 12, weight: .medium))
                                        .frame(maxWidth: .infinity, minHeight: 43)
                                        .foregroundStyle(options.format == format ? MobileTheme.accent : MobileTheme.secondary)
                                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(options.format == format ? MobileTheme.accent.opacity(0.65) : MobileTheme.line))
                                }
                            }
                        }
                    }
                    if options.format == .jpeg || options.format == .heif {
                        MobileAdjustmentSlider(title: "图像质量", value: Binding(
                            get: { qualityDraft.quality(for: options.format) },
                            set: { qualityDraft.setQuality($0, for: options.format) }),
                            range: MobileExportPreferences.qualityRange,
                            defaultValue: MobileExportPreferences.defaultJPEGQuality,
                            suffix: "%", displayScale: 100)
                    }
                    optionSection("图像尺寸") {
                        Picker("图像尺寸", selection: $options.longEdge) {
                            if !lowersFullResolution {
                                Text(sizeLabel("完整分辨率", longEdge: nil)).tag(Int?.none)
                            }
                            Text(sizeLabel("长边 4096 px", longEdge: 4096)).tag(Int?.some(4096))
                            Text(sizeLabel("长边 2048 px", longEdge: 2048)).tag(Int?.some(2048))
                            Text(sizeLabel("长边 1080 px", longEdge: 1080)).tag(Int?.some(1080))
                        }
                        .pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                        if framedCount > 0 {
                            Text("其中 \(framedCount) 张带有画框：完整分辨率会在照片四周增加框与留白像素，成品尺寸可能大于原片；长边上限按含框成品计算。")
                                .font(.system(size: 11))
                                .foregroundStyle(MobileTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("export-frame-size-note")
                        }
                        estimateRow
                        if let note = perPhotoDeadlineNote {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(MobileTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("export-estimate-per-photo")
                        }
                        if let notice = limitOffNotice {
                            Text(notice)
                                .font(.system(size: 11))
                                .foregroundStyle(MobileTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("export-estimate-limit-off")
                        }
                        if let warning = fullResolutionWarning {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                Text(warning)
                                    .font(.system(size: 11))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("export-estimate-warning")
                            }
                            .foregroundStyle(Color.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    HStack {
                        Text("色彩空间").font(.system(size: 12))
                        Spacer()
                        Picker("色彩空间", selection: $options.colorSpace) {
                            ForEach(MobileColorSpace.allCases) { space in
                                if !(options.format == .heif && space == .proPhoto) { Text(space.displayName).tag(space) }
                            }
                        }
                        .pickerStyle(.menu).font(.system(size: 12))
                    }
                    if options.format == .tiff {
                        HStack {
                            Text("位深").font(.system(size: 12))
                            Spacer()
                            Text("16 bit").font(.system(size: 12, design: .monospaced)).foregroundStyle(MobileTheme.accent)
                        }
                    }
                    optionSection("原片") {
                        Button { onExportOriginal() } label: {
                            Label("导出未修改的原片", systemImage: "doc.badge.arrow.up")
                        }
                        .buttonStyle(MobileSecondaryButtonStyle())
                        .disabled(count == 0)
                        .accessibilityIdentifier("export-original")
                        Text(originalLabel.isEmpty
                             ? "按原文件复制，不经过显影、调色与裁切，也不受上方格式、尺寸与色彩空间影响。"
                             : "按原文件复制，不经过显影、调色与裁切，也不受上方格式、尺寸与色彩空间影响；\(originalLabel)保持原格式。")
                            .font(.system(size: 11))
                            .foregroundStyle(MobileTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { requestExport() } label: {
                        Label("导出 \(count) 张照片", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(MobilePrimaryButtonStyle()).disabled(count == 0)
                }
                .padding(23)
            }
            .background(MobileTheme.surface)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: "xmark") { dismiss() }.font(.system(size: 12)).foregroundStyle(MobileTheme.secondary) }
            }
        }
        .presentationDetents([.large]).mobileSheetAppearance()
        .onChange(of: options.format) { _, _ in ensureSafeDefault() }
        .onChange(of: lowersFullResolution) { _, lowered in
            if lowered { ensureSafeDefault() }
        }
    }

    // MARK: - Estimate

    private var formatFactor: Double {
        switch options.format {
        case .jpeg: 1.0
        case .heif: 1.05
        case .png: 1.10
        case .tiff: 1.12
        }
    }

    private func estimate(for longEdge: Int?) -> MobileExportEstimate {
        MobileExportDurationPolicy.estimate(
            maxPixelCount: maxPixelCount, sourceLongEdge: sourceLongEdge, longEdge: longEdge,
            count: count, physicalMemory: physicalMemory, availableMemory: availableMemory,
            formatFactor: formatFactor)
    }

    private var currentEstimate: MobileExportEstimate { estimate(for: options.longEdge) }
    private var fullEstimate: MobileExportEstimate { estimate(for: nil) }

    private func sizeLabel(_ title: String, longEdge: Int?) -> String {
        let estimate = estimate(for: longEdge)
        guard let seconds = estimate.seconds else { return title }
        if longEdge == nil, count > 1, let perPhoto = estimate.perPhotoSeconds {
            return "\(title) · 单张约 \(MobileExportDurationPolicy.durationText(perPhoto))"
        }
        return "\(title) · 约 \(MobileExportDurationPolicy.durationText(seconds))"
    }

    private var estimateRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(count > 1 ? "预计耗时（共 \(count) 张）" : "预计耗时")
                .font(.system(size: 12))
                .foregroundStyle(MobileTheme.secondary)
            Spacer(minLength: 0)
            Text(currentEstimate.seconds.map { "约 \(MobileExportDurationPolicy.durationText($0))" } ?? "暂不可估算")
                .font(.system(size: 12, design: .monospaced)).monospacedDigit()
                .foregroundStyle(MobileTheme.secondary)
                .accessibilityIdentifier("export-estimate")
        }
    }

    /// Full resolution is removed only when **one photo** at full resolution
    /// would exceed the one-minute deadline and a lower size exists. The
    /// deadline is enforced per photo, so a multi-photo batch that totals over
    /// a minute keeps full resolution.
    private var lowersFullResolution: Bool {
        limitFullResolutionDuration && fullEstimate.exceedsMinute &&
            fullEstimate.recommendedLongEdge != nil
    }

    /// Explains the per-photo deadline when a batch total is over a minute but
    /// the full-resolution option is still offered.
    private var perPhotoDeadlineNote: String? {
        guard count > 1, limitFullResolutionDuration, options.longEdge == nil,
              let perPhoto = fullEstimate.perPhotoSeconds,
              perPhoto <= MobileExportDurationPolicy.minuteThreshold,
              let total = fullEstimate.seconds,
              total > MobileExportDurationPolicy.minuteThreshold else { return nil }
        return "1 分钟限制按单张计算：完整分辨率单张预计约 \(MobileExportDurationPolicy.durationText(perPhoto))，\(count) 张合计约 \(MobileExportDurationPolicy.durationText(total))。"
    }

    private var limitOffNotice: String? {
        guard !limitFullResolutionDuration, options.longEdge == nil,
              let seconds = fullEstimate.seconds else { return nil }
        if count > 1, let perPhoto = fullEstimate.perPhotoSeconds {
            return "1 分钟限制已关闭；完整分辨率单张预计约 \(MobileExportDurationPolicy.durationText(perPhoto))，\(count) 张合计约 \(MobileExportDurationPolicy.durationText(seconds))。"
        }
        return "1 分钟限制已关闭；完整分辨率预计约 \(MobileExportDurationPolicy.durationText(seconds))。"
    }

    private var fullResolutionWarning: String? {
        guard limitFullResolutionDuration else { return nil }
        let full = fullEstimate
        guard full.exceedsMinute, let fullSeconds = full.perPhotoSeconds else { return nil }
        let subject = count > 1 ? "完整分辨率单张预计约" : "完整分辨率预计约"
        let head = "\(subject) \(MobileExportDurationPolicy.durationText(fullSeconds))，超过 1 分钟"
        guard lowersFullResolution, let recommended = full.recommendedLongEdge else {
            return head + "；当前已是可选的最低尺寸。"
        }
        let used = options.longEdge ?? recommended
        let usedEstimate = estimate(for: used)
        let usedSeconds = usedEstimate.perPhotoSeconds ?? usedEstimate.seconds
        let usedText = usedSeconds.map {
            let prefix = count > 1 ? "单张约 " : "约 "
            return "（\(prefix)\(MobileExportDurationPolicy.durationText($0))）"
        } ?? ""
        return head + "，已停用；已使用长边 \(used) px\(usedText)。"
    }

    private func ensureSafeDefault() {
        guard options.longEdge == nil, lowersFullResolution,
              let recommended = fullEstimate.recommendedLongEdge else { return }
        options.longEdge = recommended
    }

    private func requestExport() {
        ensureSafeDefault()
        var confirmed = options
        confirmed.quality = qualityDraft.quality(for: confirmed.format)
        commit(confirmed)
    }

    private func commit(_ confirmed: MobileExportOptions) {
        preferences.confirmExport(format: confirmed.format, quality: confirmed.quality)
        onExport(confirmed)
    }

    private func optionSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 12, weight: .medium))
            content()
        }
    }
}
