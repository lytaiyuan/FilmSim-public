import Photos
import PhotosUI
import SwiftUI
import UIKit

/// Display thumbnails never enter the import pipeline. RAW labels and imports
/// resolve the original resources using the same PhotoKit resource policy.
@MainActor
struct MobilePhotoPicker: View {
    let onCancel: () -> Void
    let onSystemPicker: (() -> Void)?
    let onImport: ([String]) -> Void
    @State private var library: MobilePhotoPickerLibrary
    @State private var selected: [String] = []
    @State private var onlyRAW = false
    @State private var showsLimitedManager = false
    @State private var selectionLimitNotice = false
    @State private var submitted = false
    @State private var accessChecked = false
    @State private var didRequestInitialAccess = false
    @State private var needsForegroundCheck = false
    @State private var accessCheckRevision = 0
    #if DEBUG
    @State private var readyThumbnails: Set<String> = []
    #endif
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    init(library: MobilePhotoPickerLibrary? = nil, onCancel: @escaping () -> Void,
         onSystemPicker: (() -> Void)? = nil, onImport: @escaping ([String]) -> Void) {
        _library = State(initialValue: library ?? MobilePhotoPickerLibrary())
        self.onCancel = onCancel
        self.onSystemPicker = onSystemPicker
        self.onImport = onImport
    }

    private var accessState: MobilePhotoPickerAccessState {
        // A new presentation must validate access before it can reuse a catalog.
        accessChecked ? library.accessState : .loading
    }

    private var visibleItems: [MobilePhotoPickerItem] {
        onlyRAW ? library.rawItems : library.items
    }

    private var findingRAW: Bool { onlyRAW && library.isResolvingRAW }

    private var canReadCatalog: Bool { accessState == .ready || accessState == .limited }

    private var canImport: Bool {
        canReadCatalog && !selected.isEmpty && !submitted
    }

    private var offersSystemPicker: Bool {
        switch accessState {
        case .ready: visibleItems.isEmpty && !findingRAW
        case .loading, .limited, .denied, .restricted, .error: true
        }
    }

    private var observesThumbnails: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--filmsim-photo-import-experiment") ||
            ProcessInfo.processInfo.environment["FILMSIM_PHOTO_PICKER_DIAGNOSTICS"] == "1"
        #else
        return false
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            switch accessState {
            case .loading:
                Spacer(); ProgressView("正在读取照片").tint(MobileTheme.accent); Spacer()
            case .ready, .limited:
                filterBar
                if case .limited = accessState {
                    Button {
                        accessChecked = false
                        showsLimitedManager = true
                    } label: {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("仅显示已授权照片")
                                Text("之后新加入系统相册的照片不会自动出现，需要在这里添加。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(MobileTheme.secondary)
                            }
                            Spacer(minLength: 12)
                            Text("管理照片").foregroundStyle(MobileTheme.accent)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(MobileTheme.secondary)
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("管理可访问的照片")
                }
                if visibleItems.isEmpty {
                    Spacer()
                    if findingRAW {
                        rawProgress
                    } else {
                        Text(onlyRAW ? "暂无 RAW 照片" : "暂无可访问的照片")
                            .font(.system(size: 14)).foregroundStyle(MobileTheme.secondary)
                    }
                    Spacer()
                } else {
                    GeometryReader { _ in
                        let grid = MobilePhotoGridLayout(horizontalSizeClass: horizontalSizeClass)
                        ScrollView {
                            LazyVGrid(columns: grid.columns, spacing: 3) {
                                ForEach(visibleItems) { item in cell(item) }
                            }
                            .padding(.bottom, 16)
                        }
                    }
                    if findingRAW { rawProgress.padding(.vertical, 8) }
                }
            case .denied:
                accessMessage("请允许访问照片，以选择并读取 RAW 原片。", settings: true)
            case .restricted:
                accessMessage("系统限制了照片访问。你也可以从“文件”导入原片。", settings: false)
            case .error(let message):
                VStack(spacing: 16) {
                    Spacer()
                    Text(message).font(.system(size: 14)).foregroundStyle(MobileTheme.secondary)
                    Button("重试", action: refreshAccess).foregroundStyle(MobileTheme.accent)
                    Spacer()
                }.padding(24)
            }
            if let onSystemPicker, offersSystemPicker {
                Button("使用系统选片器", action: onSystemPicker)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(MobileTheme.accent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("photo-picker-system-fallback")
                    .padding(.bottom, 8)
            }
        }
        .background(MobileTheme.background)
        .overlay(alignment: .topLeading) {
            #if DEBUG
            if observesThumbnails, accessChecked {
                Color.clear.frame(width: 1,height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("选片缩略图状态")
                    .accessibilityIdentifier("photo-picker-thumbnail-state")
                    .accessibilityValue(readyThumbnails.sorted().joined(separator: "|"))
                    .allowsHitTesting(false)
            }
            #endif
        }
        .foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .mobileSheetAppearance()
        .background {
            LimitedPhotoLibraryPresenter(isPresented: $showsLimitedManager, onFinish: refreshAccess)
                .frame(width: 0, height: 0)
        }
        .task(id: accessCheckRevision) { await checkAccess() }
        .onDisappear {
            accessChecked = false
            didRequestInitialAccess = false
            library.stop()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                accessChecked = false
                needsForegroundCheck = true
                accessCheckRevision &+= 1
            } else if phase == .active, needsForegroundCheck {
                needsForegroundCheck = false
                if !showsLimitedManager { refreshAccess() }
            }
        }
        .onChange(of: library.items) { _, items in
            if canReadCatalog { pruneSelection(with: items) }
        }
        .onChange(of: accessState) { _, state in reconcileSelection(access: state) }
        .alert("最多选择 100 张照片", isPresented: $selectionLimitNotice) {
            Button("知道了", role: .cancel) { }
        }
    }

    private func refreshAccess() {
        accessChecked = false
        accessCheckRevision &+= 1
    }

    private func checkAccess() async {
        guard !Task.isCancelled, !needsForegroundCheck,
              scenePhase != .background, !showsLimitedManager else { return }
        let revision = accessCheckRevision
        if didRequestInitialAccess {
            await library.load()
        } else {
            await library.requestAuthorization()
        }
        guard !Task.isCancelled, revision == accessCheckRevision,
              scenePhase != .background, !showsLimitedManager else { return }
        didRequestInitialAccess = true
        reconcileSelection(access: library.accessState)
        library.setRAWFilter(onlyRAW)
        accessChecked = true
    }

    private func reconcileSelection(access: MobilePhotoPickerAccessState) {
        switch access {
        case .ready, .limited: pruneSelection(with: library.items)
        case .denied, .restricted:
            if !selected.isEmpty { selected = [] }
        case .loading, .error: break
        }
    }

    private func pruneSelection(with items: [MobilePhotoPickerItem]) {
        guard !selected.isEmpty else { return }
        let available = Set(items.map(\.id))
        let remaining = selected.filter { available.contains($0) }
        if remaining != selected { selected = remaining }
    }

    private var rawProgress: some View {
        ProgressView("正在查找 RAW 照片")
            .font(.system(size: 13))
            .tint(MobileTheme.accent)
            .foregroundStyle(MobileTheme.secondary)
    }

    private var header: some View {
        HStack {
            Button("取消", action: onCancel)
                .foregroundStyle(MobileTheme.secondary)
                .frame(minWidth: 44, minHeight: 44)
            Spacer()
            Text("选择照片").font(.system(size: 17, weight: .semibold))
            Spacer()
            Button(selected.isEmpty || !canReadCatalog ? "导入" : "导入 \(selected.count)") {
                guard canImport else { return }
                pruneSelection(with: library.items)
                guard !selected.isEmpty else { return }
                submitted = true; onImport(selected)
            }
                .foregroundStyle(canImport ? MobileTheme.accent : MobileTheme.secondary)
                .frame(minWidth: 58, minHeight: 44)
                .disabled(!canImport)
                .accessibilityIdentifier("photo-picker-import")
        }
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 5)
    }

    private var filterBar: some View {
        HStack(spacing: 22) {
            filterButton("全部照片", raw: false)
            filterButton("RAW", raw: true)
            Spacer()
            Text(findingRAW ? "已找到 \(visibleItems.count) 张" : "\(visibleItems.count) 张")
                .font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
        }.padding(.horizontal, 20).padding(.top, 4)
    }

    private func filterButton(_ title: String, raw: Bool) -> some View {
        Button {
            library.setRAWFilter(raw)
            onlyRAW = raw
        } label: {
            VStack(spacing: 10) {
                Text(title).font(.system(size: 13, weight: .medium))
                Capsule().fill(onlyRAW == raw ? MobileTheme.accent : .clear).frame(height: 2)
            }
            .foregroundStyle(onlyRAW == raw ? MobileTheme.accent : MobileTheme.secondary)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private func cell(_ item: MobilePhotoPickerItem) -> some View {
        MobilePickerCell(library: library, identifier: item.id,
                         order: selected.firstIndex(of: item.id).map { $0 + 1 }) {
            if let index = selected.firstIndex(of: item.id) { selected.remove(at: index) }
            else if selected.count < 100 {
                library.requestMetadata(for: item.id)
                selected.append(item.id)
            }
            else { selectionLimitNotice = true }
        } onReady: { ready in
            #if DEBUG
            if observesThumbnails {
                if ready { readyThumbnails.insert(item.id) }
                else { readyThumbnails.remove(item.id) }
            }
            #endif
        }
    }

    private func accessMessage(_ text: String, settings: Bool) -> some View {
        VStack(spacing: 18) {
            Spacer()
            Text(text).font(.system(size: 14)).foregroundStyle(MobileTheme.secondary).multilineTextAlignment(.center)
            if settings {
                Button("打开设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }.foregroundStyle(MobileTheme.accent).frame(minHeight: 44)
            }
            Spacer()
        }.padding(28)
    }
}

@MainActor
private struct MobilePickerCell: View {
    let library: MobilePhotoPickerLibrary
    let identifier: String
    let order: Int?
    let onSelect: () -> Void
    let onReady: (Bool) -> Void
    @State private var image: UIImage?
    @State private var imageVersion: PhotoPickerThumbnailVersion?
    @State private var failedVersion: PhotoPickerThumbnailVersion?
    @State private var request: PHImageRequestID?
    @State private var generation = UUID()
    @State private var retry = 0
    @Environment(\.displayScale) private var displayScale

    private struct ThumbnailKey: Equatable {
        let version: PhotoPickerThumbnailVersion
        let targetSize: CGSize
        let retry: Int
    }

    var body: some View {
        let metadata = library.metadata(for: identifier)
        let version = library.thumbnailVersion(for: identifier)
        let filename = metadata?.filename ?? "照片"
        let rawLabel = metadata?.isRAW == true ? "，RAW 原片" : ""
        let selectionLabel = order.map { "，已选择第 \($0) 张" } ?? ""
        Button(action: onSelect) {
            Color.clear.aspectRatio(0.86, contentMode: .fit)
                .overlay { thumbnail(version: version) }
                .overlay(alignment: .bottomLeading) {
                    if metadata?.isRAW == true {
                        Text("RAW").font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                            .padding(7)
                    }
                }
                .overlay(alignment: .topTrailing) { selectionBadge }
                .overlay { Rectangle().strokeBorder(order == nil ? .clear : MobileTheme.accent, lineWidth: 2) }
                .clipped()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(filename + rawLabel + selectionLabel)
        .accessibilityIdentifier("photo-picker-asset-\(identifier)")
        .accessibilityValue(metadata.map { $0.isRAW ? "RAW" : "图片" } ?? "正在识别格式")
        .accessibilityAddTraits(order == nil ? [] : .isSelected)
        .overlay(alignment: .bottomTrailing) {
            if failedVersion == version {
                Button { retry &+= 1 } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .padding(7)
                        .background(.black.opacity(0.65), in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("重新加载缩略图")
            }
        }
    }

    private var selectionBadge: some View {
        ZStack {
            Circle().fill(order == nil ? Color.black.opacity(0.3) : MobileTheme.accent)
            Circle().strokeBorder(order == nil ? .white.opacity(0.8) : .clear, lineWidth: 1.5)
            if let order {
                Text("\(order)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
            }
        }.frame(width: 25, height: 25).padding(7)
    }

    private func thumbnail(version: PhotoPickerThumbnailVersion) -> some View {
        GeometryReader { proxy in
            let scale = min(3, displayScale)
            let target = CGSize(width: min(512, ceil(proxy.size.width * scale)),
                                height: min(512, ceil(proxy.size.height * scale)))
            let key = ThumbnailKey(version: version, targetSize: target, retry: retry)
            ZStack {
                MobileTheme.raised
                if let image, imageVersion == version {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.system(size: 24)).foregroundStyle(MobileTheme.secondary)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
            .task(id: key) { requestThumbnail(key) }
            .onDisappear(perform: clearThumbnail)
        }
    }

    private func requestThumbnail(_ key: ThumbnailKey) {
        guard !Task.isCancelled, key.targetSize.width > 0, key.targetSize.height > 0,
              library.thumbnailVersion(for: identifier) == key.version else { return }
        let current = UUID()
        generation = current
        if let request { library.cancelThumbnail(request) }
        failedVersion = nil
        if imageVersion != key.version {
            if image != nil { onReady(false) }
            image = nil
            imageVersion = nil
        }
        request = library.requestThumbnail(id: identifier, targetSize: key.targetSize) { value in
            guard generation == current, library.thumbnailVersion(for: identifier) == key.version else { return }
            if let value {
                image = value
                imageVersion = key.version
                onReady(true)
            } else if image == nil {
                failedVersion = key.version
            }
        }
        library.requestMetadata(for: identifier)
    }

    private func clearThumbnail() {
        generation = UUID()
        if let request { library.cancelThumbnail(request) }
        request = nil
        image = nil
        imageVersion = nil
        failedVersion = nil
        onReady(false)
    }
}

@MainActor
private struct LimitedPhotoLibraryPresenter: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }
    func updateUIViewController(_ controller: UIViewController, context: Context) {
        guard isPresented, !context.coordinator.presenting else { return }
        context.coordinator.presenting = true
        DispatchQueue.main.async {
            guard controller.view.window != nil else {
                context.coordinator.presenting = false; isPresented = false; onFinish()
                return
            }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: controller) { _ in
                Task { @MainActor in
                    context.coordinator.presenting = false; isPresented = false; onFinish()
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var presenting = false }
}
