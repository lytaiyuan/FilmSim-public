import SwiftUI
import Metal
import UIKit

enum MobileEditStage: String, CaseIterable, Identifiable {
    case development = "显影前", finishing = "显影后"
    var id: Self { self }
    var tools: [EditGroup] { self == .development ? [.film, .input, .print, .edge, .date] : [.light, .color, .curves, .crop, .effects] }
}

extension EditGroup {
    var iconName: String {
        switch self {
        case .film: "film"
        case .input: "slider.horizontal.3"
        case .print: "square.stack.3d.up"
        case .edge: "rectangle.dashed"
        case .date: "calendar"
        case .light: "sun.max"
        case .color: "circle.lefthalf.filled"
        case .curves: "point.topleft.down.to.point.bottomright.curvepath"
        case .crop: "crop.rotate"
        case .effects: "circle.dotted"
        }
    }

    /// SF Symbols do not share one optical size at a fixed point size. The
    /// print stack is a tall perspective glyph, so it is drawn smaller to sit
    /// with the rest of the tool icons instead of reading as the largest one.
    var iconPointSize: CGFloat {
        switch self {
        case .print: 15
        default: 18
        }
    }
}

@MainActor
struct PhotoEditorView: View {
    @Bindable var session: MobileSession
    let onBack: () -> Void
    let onCopy: () -> Void
    let onExport: () -> Void
    let onCaptureStatus: () -> Void
    @State private var stage: MobileEditStage = .development
    @State private var tool: EditGroup = .film
    @State private var confirmReset = false
    @State private var histogram = MobileHistogramModel()
    @State private var orientation = MobileCameraOrientation.shared
    @AppStorage private var showsHistogram: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.mobileUsesExpandedDisplay) private var usesExpandedDisplay
    @Environment(\.mobileEditorLayout) private var layout
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The window is landscape while the editor is on a compact phone. The
    /// system rotates it, so a portrait lock keeps the window — and therefore
    /// this preview — portrait.
    @State private var editorOrientationToken = UUID()
    /// Fitted/zoomed scale reported by the canvas; paging is disabled above 1.
    @State private var canvasScale: CGFloat = 1

    /// Geometry arrangement for this launch's family, supplied by the
    /// policy so this shared screen never selects a family itself. Only this
    /// choice is family-specific; the photo, tools and header are shared.
    private var panesLayout: any EditorPanesProviding {
        layout.panesProvider
    }

    // The Duo inner display remains an editor at regular width; the compact
    // phone scheme can still turn into the landscape viewing presentation.
    private var fullScreen: Bool {
        layout.allowsLandscapeFullScreen && !usesExpandedDisplay &&
            horizontalSizeClass != .regular && verticalSizeClass == .compact
    }

    /// The Duo keeps its system navigation container; its side bar is where the
    /// editor's top actions belong. Other families retain the custom header.
    private var usesDuoChrome: Bool {
        guard !fullScreen else { return false }
        if #available(iOS 27.1, *) { return layout.usesFoldPanes }
        return false
    }

    init(session: MobileSession, onBack: @escaping () -> Void, onCopy: @escaping () -> Void,
         onExport: @escaping () -> Void, onCaptureStatus: @escaping () -> Void = {}, initialStage: MobileEditStage = .development,
         initialTool: EditGroup = .film, histogramPreferences: UserDefaults = .standard) {
        self.session = session; self.onBack = onBack; self.onCopy = onCopy; self.onExport = onExport
        self.onCaptureStatus = onCaptureStatus
        // A photo that already carries a mount opens in the post-development
        // stage on 「裁剪与画框」 so its frame page is what the user asked to see.
        let selection = Self.initialSelection(session: session, stage: initialStage,
                                              fallback: initialTool)
        _stage = State(initialValue: selection.stage)
        _tool = State(initialValue: selection.tool)
        _showsHistogram = AppStorage(wrappedValue: false, "FilmSim.editor.showHistogram", store: histogramPreferences)
    }

    /// A photo that already carries a mount but no filmed edge opens in the
    /// post-development stage on 「裁剪与画框」 so its frame page is what the
    /// user asked to see. Any explicit tool or stage choice is preserved.
    private static func initialSelection(session: MobileSession, stage: MobileEditStage,
                                         fallback: EditGroup)
        -> (stage: MobileEditStage, tool: EditGroup) {
        guard fallback == .film, stage == .development,
              let photo = session.currentPhoto,
              photo.edit.pictureFrame?.enabled == true,
              !photo.edit.edgeEnabled else { return (stage, fallback) }
        return (.finishing, .crop)
    }

    private var displayedTexture: MTLTexture? {
        // The histogram always measures the developed photo without mount
        // decoration. Compare-original still measures the unedited source.
        if session.isShowingOriginal { return session.preview?.original }
        return session.preview?.baseTexture ?? session.preview?.texture
    }
    private struct HistogramRequest: Hashable {
        let visible: Bool
        let active: Bool
        let photo: UUID?
        let texture: ObjectIdentifier?
        let comparing: Bool
    }
    private var histogramRequest: HistogramRequest {
        HistogramRequest(visible: showsHistogram && !fullScreen, active: scenePhase == .active, photo: session.selection,
            texture: displayedTexture.map { ObjectIdentifier($0) }, comparing: session.isShowingOriginal)
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // The editor keeps its own header on every device; the system
                // bar used to replace it on the Duo and rendered the back,
                // share and overflow actions as stock glass toolbars.
                if !fullScreen { header(in: geometry) }
                GeometryReader { content in
                    // Duo's outer camera is an active occlusion. Keep the photo
                    // and the tool panes inside the reserved edge; on the inner
                    // display (rear camera) no camera occlusion is active.
                    let occlusion = MobileLayoutInsets.resolve(layout.insetsForOcclusion, in: content)
                    let panes = panesLayout.panes(in: content, outerHeight: geometry.size.height,
                                                  horizontalSizeClass: horizontalSizeClass,
                                                  occlusion: occlusion, fullScreen: fullScreen)
                    let layout = panes.horizontal
                        ? AnyLayout(HStackLayout(spacing: panes.spacing))
                        : AnyLayout(VStackLayout(spacing: panes.spacing))
                    // Keep both children in the same view tree when changing
                    // axes: the Metal coordinator owns the viewing position.
                    layout {
                        canvas.frame(width: panes.canvas.width, height: panes.canvas.height)
                            .modifier(EditorPhotoPager(session: session,
                                                       width: panes.canvas.width,
                                                       height: panes.canvas.height,
                                                       canvasScale: canvasScale,
                                                       fullScreen: fullScreen))
                        VStack(spacing: 0) {
                            if !fullScreen {
                            stagePicker
                            toolPicker
                            EditorToolPanels(session: session, tool: tool)
                                .frame(maxHeight: .infinity)
                            }
                        }
                        .frame(width: panes.controls.width, height: panes.controls.height)
                        .clipped()
                        .background {
                            if !fullScreen {
                                // Extend only the panel's paint beneath the
                                // home indicator, leaving its layout unchanged.
                                MobileTheme.surface.ignoresSafeArea(.container, edges: .bottom)
                            }
                        }
                        .accessibilityHidden(fullScreen)
                    }
                    .offset(x: panes.origin.x, y: panes.origin.y)
                    .overlay(alignment: .topLeading) {
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") {
                            Color.clear.frame(width: 1, height: 1)
                                .accessibilityElement(children: .ignore)
                                .accessibilityIdentifier("editor-pane-layout-state")
                                .accessibilityValue(paneLayoutSnapshot(in: content))
                                .allowsHitTesting(false)
                        }
                        #endif
                    }
                }
            }
            // Preserve the same Metal coordinator across both presentation
            // modes. The window itself rotates for the landscape preview, so
            // this frame follows the geometry instead of swapping its axes.
            .frame(width: geometry.size.width, height: geometry.size.height)
            .position(x: geometry.size.width/2, y: geometry.size.height/2)
            .background(fullScreen ? Color.black : MobileTheme.background)
        }
        // The editor owns its dark surfaces, including when presented without
        // MobileRootView (for example in the isolated editor harness).
        .foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .tint(MobileTheme.accent)
        .ignoresSafeArea(.container, edges: fullScreen ? .all : [])
        .statusBarHidden(fullScreen)
        .persistentSystemOverlays(fullScreen ? .hidden : .automatic)
        .mobileCameraPortraitLayout()
        .onAppear { updateFullScreenPresentation() }
        .onChange(of: fullScreen) { _, _ in updateFullScreenPresentation() }
        .onDisappear {
            histogram.cancel(clear: true)
            // Ordinary release may leave an on-demand source running; leaving
            // the editor is actual invalidation.
            session.endCompare()
        }
        .task(id: histogramRequest) {
            guard showsHistogram, !fullScreen, scenePhase == .active else {
                histogram.cancel(clear: !showsHistogram)
                return
            }
            await histogram.update(texture: displayedTexture, isComparing: session.isShowingOriginal)
        }
        .confirmationDialog("重置此照片的全部设置？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("重置设置", role: .destructive) { session.resetCurrentEdit() }
        }
        .fullScreenCover(isPresented: Binding(get: { session.cropEditing },
                                              set: { if !$0 { session.cancelCropEditing() } })) {
            CropEditorView(session: session)
        }
        .overlay(alignment: .topLeading) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("editor-presentation-state")
                    .accessibilityLabel("编辑页显示状态")
                    .accessibilityValue(presentationSnapshot)
                    .allowsHitTesting(false)
            }
            #endif
        }
        .toolbarBackground(usesDuoChrome ? .hidden : .automatic, for: .navigationBar)
        .toolbar {
            if #available(iOS 27.1, *), usesDuoChrome {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    duoBackButton
                    duoUndoButton
                    duoMoreMenu
                    duoExportButton
                }
                .axisBehavior(.verticalPreferred)
                .sharedBackgroundVisibility(.hidden)
            }
        }
        .onAppear {
            // Let the system rotate this window while the editor is open; the
            // user's orientation lock then decides whether it actually does.
            if layout.allowsLandscapeFullScreen {
                MobileCameraOrientation.shared.setEditorLandscape(true, token: editorOrientationToken)
            }
        }
        .onDisappear {
            if layout.allowsLandscapeFullScreen {
                MobileCameraOrientation.shared.setEditorLandscape(false, token: editorOrientationToken)
            }
        }
        .mobileSystemNavigation(navigationBarVisibility: usesDuoChrome ? .automatic : .hidden)
    }

    // MARK: - Duo side actions

    @ViewBuilder private var duoBackButton: some View {
        Button(action: onBack) { duoToolbarGlyph("chevron.left", size: 18) }
            .buttonStyle(.plain)
            .accessibilityLabel("返回图库")
            .accessibilityIdentifier("editor-back")
    }

    @ViewBuilder private var duoUndoButton: some View {
        Button { session.undo() } label: { duoToolbarGlyph("arrow.uturn.backward", size: 17) }
            .buttonStyle(.plain)
            .disabled(!session.canUndo)
            .accessibilityLabel("撤销调整")
            .accessibilityIdentifier("editor-undo")
    }

    @ViewBuilder private var duoMoreMenu: some View {
        Menu { editorMenuActions } label: { duoToolbarGlyph("ellipsis", size: 18) }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("更多编辑选项")
            .accessibilityIdentifier("editor-more-options")
    }

    @ViewBuilder private var duoExportButton: some View {
        Button(action: onExport) { duoToolbarGlyph("square.and.arrow.up", size: 18, accent: true) }
            .buttonStyle(.plain)
            .accessibilityLabel("导出当前照片")
            .accessibilityIdentifier("editor-export")
    }

    private func duoToolbarGlyph(_ systemName: String, size: CGFloat, accent: Bool = false) -> some View {
        Image(systemName: systemName)
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(accent ? MobileTheme.accent : MobileTheme.text)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var editorMenuActions: some View {
        Button("复制设置", systemImage: "doc.on.doc", action: onCopy)
        Button("粘贴设置", systemImage: "document.on.clipboard") { session.pasteSettings() }.disabled(!session.canPaste)
        if let photo = session.currentPhoto {
            Button(photo.isFavorite ? "取消收藏" : "收藏", systemImage: photo.isFavorite ? "heart.slash" : "heart") { session.toggleFavorite(photo.id) }
            if photo.captureMetadata != nil {
                Button(session.capturePhotoSave(for: photo.id)?.status.displayName ?? "拍摄原片保存状态",
                       systemImage: "camera", action: onCaptureStatus)
                    .accessibilityIdentifier("editor-capture-original-status")
            }
        }
        Divider()
        Button {
            showsHistogram.toggle()
        } label: {
            Label(showsHistogram ? "隐藏直方图" : "显示直方图", systemImage: "chart.bar.xaxis")
        }
        .accessibilityIdentifier("editor-histogram-toggle")
        Button("重置所有设置", systemImage: "arrow.counterclockwise", role: .destructive) { confirmReset = true }
    }

    private func updateFullScreenPresentation() {
        session.endGesture()
        session.setComparing(false)
        if fullScreen {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
    }

    #if DEBUG
    // Read the system region independently of editorPanes so the UI regression
    // can compare the actual canvas with the physical fold, including when flat.
    private func paneLayoutSnapshot(in geometry: GeometryProxy) -> String {
        let global = geometry.frame(in: .global)
        var state: [String: Any] = ["contentFrame": [global.minX, global.minY, global.width, global.height],
            "layoutOrientation": orientation.layoutOrientation.rawValue,
            "expandedDisplay": usesExpandedDisplay]
        if #available(iOS 27.1, *), let divisions = layout.debugDivisions(in: geometry) {
            state["divisions"] = divisions
        }
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private var presentationSnapshot: String {
        let state: [String: Any] = ["fullScreen": fullScreen,
                                    "snapshot": session.previewSnapshot != nil,
            "finishedPreviewReady": session.finishedPreviewReady,
            "stage": stage.rawValue, "tool": tool.rawValue]
        guard let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
    #endif

    private func header(in geometry: GeometryProxy) -> some View {
        var titleLimit: CGFloat?
        var leadingInset: CGFloat = 0
        var trailingInset: CGFloat = 0
        if #available(iOS 27.1, *),
           let region = layout.foldDivisionFrame(in: geometry),
           region.height > region.width {
            if region.minX <= 0 { leadingInset = max(0, region.maxX) }
            else if region.maxX >= geometry.size.width { trailingInset = geometry.size.width - region.minX }
            else { titleLimit = max(0, region.minX - 62) }
        }
        return HStack(spacing: 6) {
            if !usesDuoChrome {
                Button(action: onBack) { Image(systemName: "chevron.left").font(.system(size: 17)).frame(width: 40, height: 44) }
                    .accessibilityLabel("返回图库")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(session.currentPhoto?.filename ?? "照片").font(.system(size: 12, weight: .medium)).lineLimit(1)
                    .accessibilityIdentifier("editor-filename")
                if let photo = session.currentPhoto {
                    Text("\(photo.isRAW ? "RAW  ·  " : "")\(photo.width) × \(photo.height)")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(MobileTheme.secondary)
                }
            }
            .frame(maxWidth: titleLimit, alignment: .leading)
            Spacer(minLength: 5)
            if !usesDuoChrome {
                Button { session.undo() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 16)).frame(width: 36, height: 44)
                }
                .disabled(!session.canUndo).accessibilityLabel("撤销调整")
                Menu {
                    editorMenuActions
                } label: { Image(systemName: "ellipsis").font(.system(size: 17)).frame(width: 34, height: 44) }
                .accessibilityLabel("更多编辑选项")
                .accessibilityIdentifier("editor-more-options")
                Button(action: onExport) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 17)).frame(width: 36, height: 44)
                        .foregroundStyle(MobileTheme.accent)
                }
                .accessibilityLabel("导出当前照片")
            }
        }
        .foregroundStyle(MobileTheme.text)
        .padding(.horizontal, 8).padding(.bottom, 5)
        .padding(.leading, leadingInset).padding(.trailing, trailingInset)
    }

    private var canvas: some View {
        ZStack(alignment: .bottom) {
            ZStack {
                MetalPhotoCanvas(session: session, allowsZoom: true,
                                 resultOnly: fullScreen, showsImage: !fullScreen || session.finishedPreviewReady,
                                 blackBackground: fullScreen,
                                 onViewportScaleChange: { canvasScale = $0 })
                // The last completed preview for this edit, painted until the
                // live render lands. It is already sRGB and already carries the
                // crop/edge geometry, so it needs no viewport transform.
                if session.preview == nil, let snapshot = session.previewSnapshot {
                    Image(decorative: snapshot, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .overlay(alignment: .topTrailing) {
                if !fullScreen, showsHistogram, session.preview != nil {
                    MobileHistogramView(histogram: histogram.histogram)
                        .frame(width: 144, height: 76)
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, fullScreen ? 0 : 12).padding(.top, fullScreen ? 0 : 5)
            .padding(.bottom, fullScreen ? 0 : 45)
            if session.previewRendering {
                if fullScreen {
                    ProgressView().tint(MobileTheme.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                } else {
                VStack {
                    HStack(spacing: 7) {
                        ProgressView().scaleEffect(0.7).tint(MobileTheme.accent)
                        Text("正在显影").font(.system(size: 10)).foregroundStyle(MobileTheme.secondary)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(20).allowsHitTesting(false)
                }
            }
            if !fullScreen { HStack {
                Text(session.isShowingOriginal ? "原片" : "显影结果")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(session.isShowingOriginal ? MobileTheme.text : MobileTheme.accent)
                Spacer()
                Image(systemName: "rectangle.on.rectangle")
                    .font(.system(size: 14, weight: .light))
                Text("按住对比").font(.system(size: 10))
            }
            .padding(.horizontal, 19).padding(.bottom, 16)
            .foregroundStyle(MobileTheme.secondary)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in session.setComparing(true) }.onEnded { _ in session.setComparing(false) })
            .accessibilityElement(children: .combine)
            .accessibilityLabel("按住查看原片")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { session.setComparing(!session.isComparing) }
            }
        }
    }

    private struct StageButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .opacity(configuration.isPressed ? 0.65 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
    }

    private var stagePicker: some View {
        HStack(spacing: 0) {
            ForEach(MobileEditStage.allCases) { value in
                Button {
                    guard stage != value else { return }
                    stage = value
                    tool = value.tools[0]
                } label: {
                    Text(value.rawValue).font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 39)
                    .foregroundStyle(stage == value ? MobileTheme.accent : MobileTheme.secondary)
                    .background(stage == value ? MobileTheme.raised : .clear)
                    .overlay(alignment: .bottom) { Rectangle().fill(stage == value ? MobileTheme.accent : .clear).frame(height: 1.5) }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(stage == value ? .isSelected : [])
            }
        }
        .buttonStyle(StageButtonStyle())
        .background(MobileTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(MobileTheme.line).frame(height: 1) }
    }

    /// The post-development crop tool carries stable `.crop` identity and the
    /// wider caption 「裁剪与画框」; its label lives in `EditGroup.displayName`.
    /// Two caption lines are reserved for every tool so the icons and the first
    /// text baseline stay aligned on the narrowest phone and in the landscape
    /// split pane while the longer title stays readable.
    private func toolCaption(_ value: EditGroup) -> String {
        value.displayName
    }

    private var toolPicker: some View {
        HStack(spacing: 0) {
            ForEach(stage.tools) { value in
                Button { tool = value } label: {
                    VStack(spacing: 7) {
                        // One reserved icon slot keeps every caption on the
                        // same baseline, whatever the symbol's own bounds are.
                        Image(systemName: value.iconName)
                            .font(.system(size: value.iconPointSize, weight: .light))
                            .frame(height: 18)
                        Text(toolCaption(value))
                            .font(.system(size: 10, weight: tool == value ? .medium : .regular))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .frame(height: 26, alignment: .top)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .foregroundStyle(tool == value ? MobileTheme.accent : MobileTheme.secondary)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(toolCaption(value))
                .accessibilityAddTraits(tool == value ? .isSelected : [])
            }
        }
        .background(MobileTheme.surface)
    }
}