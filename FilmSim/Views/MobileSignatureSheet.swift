import SwiftUI
import Foundation
import CoreGraphics
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Signature sheet

/// Personal-signature editor. Three kinds share one draft: none, typed text and
/// an immutable PNG asset from the local library. Import and library changes
/// are explicit actions; 「完成」 commits one placement through the session, and
/// 取消 leaves the photo untouched. Draft selection and preview are local, so
/// switching photos can never apply a pending choice to the wrong image.
@MainActor
struct MobileSignatureSheet: View {
    let session: MobileSession

    @Environment(\.dismiss) private var dismiss
    @State private var draft: SignaturePlacement
    @State private var tab: MobileSignatureKind
    @State private var library: [MobileSignatureLibraryEntry] = []
    @State private var staged: MobileSignatureStagedImport?
    @State private var stagedName = ""
    @State private var textName = ""
    @State private var previewBackground: MobileSignaturePreviewBackground = .checkerboard
    @State private var previewImage: CGImage?
    @State private var previewError: String?
    @State private var errorMessage: String?
    @State private var libraryMessage: String?
    @State private var isWorking = false
    @State private var showsFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var pendingReplaceEntryID: UUID?
    @State private var renameEntry: MobileSignatureLibraryEntry?
    @State private var renameDraft = ""
    @State private var removeEntry: MobileSignatureLibraryEntry?

    init(session: MobileSession, initialTab: MobileSignatureKind) {
        self.session = session
        let placement = session.frameSignature()
        _draft = State(initialValue: placement)
        _tab = State(initialValue: initialTab)
        _stagedName = State(initialValue: "")
    }

    /// Kind and tint identities are not CaseIterable; enumerate them in the
    /// documented order.
    private static let signatureKinds: [MobileSignatureKind] = [.none, .text, .png]
    private static let signatureTints: [MobileSignatureTint] = [.original, .black, .white]

    private var textValue: String {
        MobileFrameTextOverride.sanitized(draft.text, for: .author)
    }

    private var textTooLong: Bool {
        draft.text.count > MobileSignatureLibraryEntry.maximumTextCharacters
    }

    private var canCommit: Bool {
        guard !isWorking else { return false }
        switch tab {
        case .none: return true
        case .text: return !textValue.isEmpty && !textTooLong
        case .png: return draft.png != nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MobileSheetHeading(title: "个人签名")
                    Text("签名只印在这张照片上。我的签名库里的已有签名不会自动套用到新照片。")
                        .font(.system(size: 10))
                        .foregroundStyle(MobileTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    MobileFrameSegmented(
                        options: Self.signatureKinds.map { .init(value: $0, title: $0.displayName) },
                        selection: tab,
                        accessibilityTitle: "签名类型",
                        onSelect: { tab = $0 })
                    .accessibilityIdentifier("signature-kind")

                    previewArea
                    if tab == .text { textEditor }
                    if tab == .png { pngEditor }
                    librarySection
                    if let errorMessage { errorBox(errorMessage) }
                    if let libraryMessage { noticeBox(libraryMessage) }
                    if draft.kind != .none {
                        Button("从当前照片移除签名") {
                            session.resetFrameSignature()
                            session.clearFrameSignatureUnavailable()
                            dismiss()
                        }
                        .buttonStyle(MobileSecondaryButtonStyle())
                        .accessibilityLabel("从当前照片移除签名")
                    }
                }
                .padding(20)
            }
            .background(MobileTheme.surface)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", systemImage: "xmark") { cancel() }
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondary)
                        .accessibilityLabel("取消签名编辑")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { complete() }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(canCommit ? MobileTheme.accent : MobileTheme.secondary)
                        .disabled(!canCommit)
                        .accessibilityLabel("完成签名编辑")
                        .accessibilityValue(canCommit ? "" : commitDisabledReason)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") { MobileKeyboard.dismiss() }
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityIdentifier("signature-keyboard-dismiss")
                }
            }
        }
        .presentationDetents([.large])
        .mobileSheetAppearance()
        .accessibilityIdentifier("signature-sheet")
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.png]) { result in
            handleFileImport(result)
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await importPhotoItem(item) }
        }
        .alert("重命名签名", isPresented: Binding(get: { renameEntry != nil },
                                               set: { if !$0 { renameEntry = nil } })) {
            TextField("名称", text: $renameDraft)
            Button("保存") { commitRename() }
                .accessibilityLabel("保存签名名称")
            Button("取消", role: .cancel) { renameEntry = nil }
        } message: {
            Text("只修改签名库里的名称，不影响已经使用这张签名的照片。")
        }
        .confirmationDialog("从我的签名移除「\(removeEntry?.name ?? "")」？",
                            isPresented: Binding(get: { removeEntry != nil },
                                                 set: { if !$0 { removeEntry = nil } }),
                            titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                let entry = removeEntry
                removeEntry = nil
                if let entry { Task { await removeFromLibrary(entry) } }
            }
            Button("取消", role: .cancel) { removeEntry = nil }
        } message: {
            Text("只从签名库移除。已经使用这张签名的照片仍保留原来的签名。")
        }
        .task { await reloadLibrary() }
        .task(id: previewKey) { await loadPreview() }
        .onDisappear {
            // A staged PNG that was never committed must not outlive the sheet.
            if let staged, !isWorking {
                Task { await session.discardStagedSignature(staged) }
            }
        }
    }

    private var commitDisabledReason: String {
        switch tab {
        case .none: return ""
        case .text:
            if textValue.isEmpty { return "请先输入文字签名" }
            return "文字超过 \(MobileSignatureLibraryEntry.maximumTextCharacters) 字"
        case .png:
            return "请先选择或导入一张 PNG 签名"
        }
    }

    // MARK: Preview

    private var previewKey: String {
        var parts = [tab.rawValue, previewBackground.rawValue, draft.pngTint.rawValue]
        if let staged { parts.append("staged:\(staged.id.uuidString)") }
        if let asset = draft.png { parts.append(asset.sha256) }
        return parts.joined(separator: "|")
    }

    private func loadPreview() async {
        guard tab == .png else {
            previewImage = nil
            previewError = nil
            return
        }
        if let staged, draft.png?.sha256 == staged.asset.sha256 {
            do {
                let image = try await session.signatureStore.stagedPreviewImage(
                    staged, background: previewBackground, tint: draft.pngTint)
                guard !Task.isCancelled else { return }
                previewImage = image
                previewError = nil
            } catch {
                guard !Task.isCancelled else { return }
                previewImage = nil
                previewError = error.localizedDescription
            }
            return
        }
        guard let asset = draft.png else {
            previewImage = nil
            previewError = nil
            return
        }
        let image = await session.signatureLibraryPreview(for: asset,
                                                          background: previewBackground,
                                                          tint: draft.pngTint)
        guard !Task.isCancelled else { return }
        previewImage = image
        previewError = image == nil ? "签名预览不可用，请重新选择签名文件。" : nil
    }

    private var previewArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 11).fill(MobileTheme.background)
                switch tab {
                case .none:
                    Text("没有使用个人签名")
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondary)
                case .text:
                    Text(textValue.isEmpty ? "输入文字后这里实时预览" : textValue)
                        .font(.system(size: 26,
                                      weight: MobileFrameUI.signatureWeight(draft.weight)))
                        .foregroundStyle(textPreviewColor)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.center)
                        .padding(12)
                case .png:
                    if let previewImage {
                        Image(decorative: previewImage, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(8)
                    } else if let previewError {
                        Text(previewError)
                            .font(.system(size: 10))
                            .foregroundStyle(Color.orange)
                            .multilineTextAlignment(.center)
                            .padding(12)
                    } else {
                        ProgressView().controlSize(.small).tint(MobileTheme.secondary)
                    }
                }
            }
            .frame(height: 118)
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(MobileTheme.line))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("签名预览")
            .accessibilityValue(previewAccessibilityValue)

            if tab == .png {
                HStack(spacing: 10) {
                    Text("预览底色").font(.system(size: 10)).foregroundStyle(MobileTheme.secondary)
                    ForEach(MobileSignaturePreviewBackground.allCases, id: \.self) { background in
                        MobileFrameChip(title: background.displayName,
                                        selected: previewBackground == background) {
                            previewBackground = background
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityLabel("PNG 预览底色")
            }
        }
    }

    private var previewAccessibilityValue: String {
        switch tab {
        case .none: return "未使用签名"
        case .text: return textValue.isEmpty ? "无文字" : textValue
        case .png: return previewImage == nil ? "暂无预览" : "PNG 预览，\(previewBackground.displayName)"
        }
    }

    private var textPreviewColor: Color {
        switch draft.color.mode {
        case .automatic: return MobileTheme.text
        case .fixed(let colour): return MobileFrameUI.color(colour)
        }
    }

    // MARK: Text editor

    private var textEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("文字签名")
            HStack(spacing: 8) {
                TextField("输入文字签名", text: binding(\.text))
                    .font(.system(size: 14))
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 11)
                    .frame(minHeight: 40)
                    .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(textTooLong ? Color.orange.opacity(0.7) : MobileTheme.line))
                    .accessibilityLabel("文字签名内容")
                    .accessibilityValue(draft.text)
                Text("\(draft.text.count)/\(MobileSignatureLibraryEntry.maximumTextCharacters)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(textTooLong ? Color.orange : MobileTheme.secondary)
            }
            if textTooLong {
                Text("文字签名最多 \(MobileSignatureLibraryEntry.maximumTextCharacters) 字，超出部分无法保存。")
                    .font(.system(size: 9))
                    .foregroundStyle(Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Text("字体").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    .frame(width: 36, alignment: .leading)
                Text(MobileSignatureFont.system.displayName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(MobileTheme.text.opacity(0.82))
                Spacer(minLength: 0)
            }
            .accessibilityLabel("文字签名字体：系统字体")
            HStack(spacing: 10) {
                Text("粗细").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    .frame(width: 36, alignment: .leading)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(MobileSignatureWeight.allCases, id: \.self) { weight in
                            MobileFrameChip(title: weight.displayName, selected: draft.weight == weight) {
                                draft.weight = weight
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityLabel("文字签名粗细")
            HStack(spacing: 10) {
                Text("颜色").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    .frame(width: 36, alignment: .leading)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(Array(MobileSignatureColor.presets.enumerated()), id: \.offset) { _, item in
                            MobileFrameChip(title: item.name, selected: draft.color == item.color) {
                                draft.color = item.color
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .accessibilityLabel("文字签名颜色")
            HStack(spacing: 8) {
                TextField("签名名称（可选）", text: $textName)
                    .font(.system(size: 12))
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 34)
                    .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.line))
                    .accessibilityLabel("要保存的签名名称")
                Button {
                    Task { await saveTextToLibrary() }
                } label: {
                    Text("存入我的签名")
                        .font(.system(size: 11))
                        .frame(minHeight: 34)
                        .padding(.horizontal, 12)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.accent.opacity(0.4)))
                }
                .buttonStyle(.plain)
                .foregroundStyle(MobileTheme.accent)
                .disabled(textValue.isEmpty || textTooLong || isWorking)
                .opacity(textValue.isEmpty || textTooLong ? 0.45 : 1)
                .accessibilityLabel("把文字签名存入我的签名")
            }
        }
    }

    // MARK: PNG editor

    private var pngEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("PNG 签名")
            if let asset = draft.png {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(asset.pixelWidth) × \(asset.pixelHeight) px")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(MobileTheme.secondary)
                        if let entry = library.first(where: { $0.asset?.sha256 == asset.sha256 }) {
                            Text("来自我的签名：\(entry.name)")
                                .font(.system(size: 9))
                                .foregroundStyle(MobileTheme.secondary)
                                .lineLimit(1)
                            if entry.hasTransparentPixels == false {
                                Text("这张签名带有实色背景，白底也会显示。")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else if let staged, staged.asset.sha256 == asset.sha256 {
                            Text("新图片尚未存入我的签名")
                                .font(.system(size: 9))
                                .foregroundStyle(MobileTheme.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Button("移除图片") {
                        draft.png = nil
                        discardStaged()
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.accent)
                    .buttonStyle(.plain)
                    .accessibilityLabel("移除所选 PNG 图片")
                }
            } else {
                Text("选择一张透明背景的 PNG 签名；也可以从「照片」选择原图。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    pendingReplaceEntryID = nil
                    showsFileImporter = true
                } label: {
                    Label("从文件导入", systemImage: "doc")
                        .font(.system(size: 11))
                }
                .buttonStyle(MobileSecondaryButtonStyle())
                .accessibilityLabel("从文件导入 PNG 签名")
                PhotosPicker(selection: $photoItem, matching: .images, preferredItemEncoding: .current) {
                    Label("从照片选择", systemImage: "photo")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(MobileTheme.text)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(MobileTheme.line))
                }
                .accessibilityLabel("从照片选择 PNG 签名")
            }
            Text("文件导入只接受 .png；照片选择会请求原始表示，若提供方只返回其他格式，请改用「文件」导入原 PNG。")
                .font(.system(size: 9))
                .foregroundStyle(MobileTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Text("着色").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
                    .frame(width: 36, alignment: .leading)
                ForEach(Self.signatureTints, id: \.self) { tint in
                    MobileFrameChip(title: tint.displayName, selected: draft.pngTint == tint) {
                        draft.pngTint = tint
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityLabel("PNG 着色方式")
            Toggle(isOn: binding(\.trimTransparentPadding)) {
                Text("裁除透明外边").font(.system(size: 11))
            }
            .tint(MobileTheme.accent)
            .controlSize(.mini)
            .accessibilityLabel("裁除透明外边")

            if staged != nil {
                HStack(spacing: 8) {
                    TextField("签名名称", text: $stagedName)
                        .font(.system(size: 12))
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.line))
                        .accessibilityLabel("新 PNG 签名的名称")
                    Button {
                        Task { await saveStagedToLibrary() }
                    } label: {
                        Text("存入我的签名")
                            .font(.system(size: 11))
                            .frame(minHeight: 34)
                            .padding(.horizontal, 12)
                            .background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MobileTheme.accent.opacity(0.4)))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(MobileTheme.accent)
                    .disabled(isWorking)
                    .accessibilityLabel("把新 PNG 存入我的签名")
                }
            }
        }
    }

    // MARK: Library

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                sectionTitle("我的签名")
                Spacer(minLength: 0)
                if isWorking { ProgressView().controlSize(.mini).tint(MobileTheme.secondary) }
            }
            if library.isEmpty {
                Text("还没有保存的签名。可以从上方存入文字或图片签名。")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 7) {
                    ForEach(library) { entry in
                        libraryRow(entry)
                    }
                }
            }
        }
    }

    private func libraryRow(_ entry: MobileSignatureLibraryEntry) -> some View {
        HStack(spacing: 10) {
            MobileSignatureLibraryThumb(session: session, entry: entry)
                .frame(width: 46, height: 32)
                .background(MobileTheme.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(MobileTheme.line))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(entry.source == .png
                     ? "PNG · \(entry.asset?.pixelWidth ?? 0) × \(entry.asset?.pixelHeight ?? 0)"
                     : "文字 · \(entry.text)")
                    .font(.system(size: 9))
                    .foregroundStyle(MobileTheme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button("使用") { apply(entry) }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(MobileTheme.accent)
                .accessibilityLabel("使用签名 \(entry.name)")
            Menu {
                Button("重命名", systemImage: "pencil") { beginRename(entry) }
                if entry.source == .png {
                    Button("替换图像", systemImage: "arrow.triangle.2.circlepath") {
                        pendingReplaceEntryID = entry.id
                        showsFileImporter = true
                    }
                }
                Button("从列表移除", systemImage: "trash", role: .destructive) {
                    removeEntry = entry
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(MobileTheme.secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("签名 \(entry.name) 的更多操作")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(MobileTheme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(MobileTheme.line))
    }

    // MARK: Actions

    private func sectionTitle(_ title: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(MobileTheme.text)
            Rectangle().fill(MobileTheme.line).frame(height: 1)
        }
    }

    private func errorBox(_ message: String) -> some View {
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
        .accessibilityLabel("签名操作失败：\(message)")
    }

    private func noticeBox(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 10))
            .foregroundStyle(MobileTheme.accent)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MobileTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel(message)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<SignaturePlacement, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: keyPath] },
                set: { draft[keyPath: keyPath] = $0 })
    }

    private func apply(_ entry: MobileSignatureLibraryEntry) {
        draft.savedSignatureID = entry.id.uuidString
        switch entry.source {
        case .png:
            draft.kind = .png
            draft.png = entry.asset
            draft.trimTransparentPadding = true
            discardStaged()
        case .text:
            draft.kind = .text
            draft.text = entry.text
            draft.font = entry.font ?? .system
            draft.weight = entry.weight ?? .regular
            draft.color = MobileSignatureColor(stored: entry.color ?? "auto") ?? .automatic
        }
        tab = entry.source == .png ? .png : .text
        errorMessage = nil
        libraryMessage = "已选择签名「\(entry.name)」"
    }

    private func cancel() {
        if let staged {
            Task { await session.discardStagedSignature(staged) }
        }
        dismiss()
    }

    private func complete() {
        guard canCommit else { return }
        var placement = draft
        switch tab {
        case .none:
            placement.kind = .none
        case .text:
            placement.text = textValue
            placement.kind = .text
        case .png:
            guard placement.png != nil else { return }
            placement.kind = .png
        }
        if let staged, tab == .png, placement.png?.sha256 == staged.asset.sha256 {
            Task { await commitStagedThenApply(placement) }
            return
        }
        commit(placement)
    }

    private func commit(_ placement: SignaturePlacement) {
        session.updateFrameSignature { $0 = placement }
        session.clearFrameSignatureUnavailable()
        dismiss()
    }

    private func commitStagedThenApply(_ placement: SignaturePlacement) async {
        guard let staged else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let entry = try await session.commitStagedSignature(staged)
            self.staged = nil
            var placement = placement
            placement.png = entry.asset
            placement.savedSignatureID = entry.id.uuidString
            session.updateFrameSignature { $0 = placement }
            session.clearFrameSignatureUnavailable()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadLibrary() async {
        library = await session.signatureLibraryEntries()
    }

    private func discardStaged() {
        guard let staged else { return }
        self.staged = nil
        Task { await session.discardStagedSignature(staged) }
    }

    // MARK: Import

    private func handleFileImport(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            guard nsError.code != NSUserCancelledError else { return }
            errorMessage = error.localizedDescription
        case .success(let url):
            Task { await importFile(url) }
        }
    }

    private func importFile(_ url: URL) async {
        isWorking = true
        defer { isWorking = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if let replaceID = pendingReplaceEntryID {
                pendingReplaceEntryID = nil
                let entry = try await session.signatureStore.replacePNG(id: replaceID, data: data)
                await reloadLibrary()
                if draft.png != nil { apply(entry) }
                libraryMessage = "已替换「\(entry.name)」的图像；已使用旧图像的照片仍保留旧签名。"
                return
            }
            let staged = try await session.stageSignaturePNG(data: data, name: "PNG 签名")
            adoptStaged(staged)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importPhotoItem(_ item: PhotosPickerItem) async {
        isWorking = true
        defer { isWorking = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                errorMessage = "照片选择器没有返回图片数据。请改用「文件」导入原始 PNG。"
                return
            }
            let staged = try await session.stageSignaturePNG(data: data, name: "PNG 签名")
            adoptStaged(staged)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func adoptStaged(_ staged: MobileSignatureStagedImport) {
        self.staged = staged
        stagedName = staged.name
        draft.kind = .png
        draft.png = staged.asset
        tab = .png
        errorMessage = nil
        libraryMessage = staged.hasTransparentPixels
            ? "新图片已验证，可以预览并存入我的签名。"
            : "新图片已验证，但这张签名带有实色背景，白底也会显示。"
    }

    private func saveStagedToLibrary() async {
        guard let staged, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            var entry = try await session.commitStagedSignature(staged)
            self.staged = nil
            let name = MobileSignatureLibraryEntry.sanitizedName(stagedName)
            if !name.isEmpty, name != entry.name {
                entry = try await session.renameSignature(id: entry.id, to: name)
            }
            await reloadLibrary()
            apply(entry)
            libraryMessage = "已存入我的签名：\(entry.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveTextToLibrary() async {
        guard !isWorking else { return }
        let text = textValue
        guard !text.isEmpty, !textTooLong else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let entry = try await session.saveTextSignature(name: textName, text: text,
                                                            font: draft.font, weight: draft.weight,
                                                            color: draft.color)
            await reloadLibrary()
            apply(entry)
            libraryMessage = "已存入我的签名：\(entry.name)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Library maintenance

    private func beginRename(_ entry: MobileSignatureLibraryEntry) {
        renameDraft = entry.name
        renameEntry = entry
    }

    private func commitRename() {
        guard let entry = renameEntry else { return }
        renameEntry = nil
        let name = renameDraft
        Task {
            do {
                let updated = try await session.renameSignature(id: entry.id, to: name)
                await reloadLibrary()
                libraryMessage = "已重命名为「\(updated.name)」"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeFromLibrary(_ entry: MobileSignatureLibraryEntry) async {
        do {
            try await session.removeSignatureFromLibrary(id: entry.id)
            await reloadLibrary()
            libraryMessage = "已从我的签名移除「\(entry.name)」。已经使用它的照片仍保留原签名。"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Library thumbnail

/// Small preview of one saved signature. PNG previews are generated by the
/// store (with the checkerboard background); text previews use the stored
/// style and the editor's Core-text-like system face.
@MainActor
private struct MobileSignatureLibraryThumb: View {
    let session: MobileSession
    let entry: MobileSignatureLibraryEntry
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(3)
            } else if entry.source == .text {
                Text(entry.text)
                    .font(.system(size: 9, weight: MobileFrameUI.signatureWeight(entry.weight ?? .regular)))
                    .foregroundStyle(MobileTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(3)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: 10))
                    .foregroundStyle(MobileTheme.secondary)
            }
        }
        .task(id: entry.asset?.sha256) {
            guard entry.source == .png, let asset = entry.asset else { return }
            image = await session.signatureLibraryPreview(for: asset, background: .checkerboard, tint: .original)
        }
    }
}
