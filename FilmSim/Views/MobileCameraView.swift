import SwiftUI
import AVFoundation
import UIKit

private enum MobileCameraParameter: String, CaseIterable, Identifiable {
    case whiteBalance = "WB", aperture = "光圈", shutter = "快门", iso = "ISO", exposure = "EV"
    var id: Self { self }
}

private enum MobileCameraReviewAction: Equatable { case saving, retaking, closing }

@MainActor
struct MobileCameraView: View {
    let onCancel: () -> Void
    let onCapture: (MobileStagedCapture) async throws -> Void
    @State private var controller: MobileCameraController
    @State private var parameter: MobileCameraParameter = .shutter
    @State private var panel: MobileCameraPanel?
    @State private var captureWasConfirmed = false
    @State private var isVisible = false
    @State private var selectingZoom = false
    @State private var switchingPosition = false
    @State private var windowSize = CGSize.zero
    #if DEBUG && targetEnvironment(simulator)
    private let simulationEnabled: Bool
    @State private var simulatedCamera: DuoCameraSimulationCamera
    @State private var simulatedAspect: DuoCameraSimulationAspect = .photo
    @State private var simulatedFrontCropOrientation: DuoCameraSimulationCropOrientation = .automatic
    @State private var mirrorsSimulatedFront = true
    #endif
    @Environment(\.mobileUsesExpandedDisplay) private var usesExpandedDisplay
    @Environment(\.mobileCameraLayout) private var layoutPolicy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saveOriginalsToPhotos = MobileCapturePreferences.load().saveOriginalsToPhotos
    @State private var rememberCameraSettings = MobileCapturePreferences.load().rememberCameraSettings
    @State private var showsGrid = MobileCapturePreferences.load().showsGrid
    @State private var showsLevel = MobileCapturePreferences.load().showsLevel
    @State private var showsHistogram = MobileCapturePreferences.load().showsHistogram
    @State private var levelModel = MobileCameraLevelModel()
    @State private var showsSettings = false
    @State private var pendingCapture: MobileStagedCapture?
    @State private var pendingNativePreview: MobileCaptureNativePreview?
    @State private var reviewAction: MobileCameraReviewAction?
    @State private var localError: String?
    @State private var captureNotice: String?
    @State private var modeNotice: String?
    @State private var showsOriginalShare = false
    @State private var captureTask: Task<Void, Never>?
    @State private var previewWork = MobileCaptureReviewPreviewWork()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    init(onCancel: @escaping () -> Void,
         onCapture: @escaping (MobileStagedCapture) async throws -> Void,
         controller: MobileCameraController? = nil, initialCapture: MobileStagedCapture? = nil) {
        self.onCancel = onCancel
        self.onCapture = onCapture
        _controller = State(initialValue: controller ?? MobileCameraController())
        _pendingCapture = State(initialValue: initialCapture)
        _captureWasConfirmed = State(initialValue: initialCapture?.reviewDisposition == .authorized)
        #if DEBUG && targetEnvironment(simulator)
        let simulation = DuoCameraSimulationConfiguration()
        simulationEnabled = simulation != nil
        _simulatedCamera = State(initialValue: simulation?.camera ?? .rearMain)
        #endif
    }

    /// The camera layout policy also names the logical front capture route:
    /// the Duo front is true JPEG; phone and iPad let the physical front use
    /// its available AVFoundation RAW formats.
    private var routePolicy: MobileCameraRoutePolicy {
        layoutPolicy.frontCameraRequiresJPEG ? .jpegFront : .rawWhenAvailable
    }

    private var takingPhoto: Bool {
        controller.state == .capturing || reviewAction != nil ||
            (captureTask != nil && !controller.isPreparingCapture)
    }
    private var canAdjust: Bool {
        controller.state == .running && !takingPhoto && !selectingZoom && !switchingPosition && pendingCapture == nil
    }
    private var errorText: String? { localError ?? controller.errorMessage }
    private var exposureNotice: String? {
        guard let exposure = controller.exposureState, exposure.atLimit || exposure.previewExposureLimited else { return nil }
        return exposure.notice
    }

    var body: some View {
        GeometryReader { geometry in
            let occlusion = MobileLayoutInsets.resolve(layoutPolicy.insetsForOcclusion, in: geometry)
            let layout = MobileCameraLayout(size: geometry.size, safeArea: geometry.safeAreaInsets,
                                            nativeLandscape: layoutPolicy.nativeWindowAxes && geometry.size.width > geometry.size.height,
                                            portraitAspectRatio: previewPortraitAspectRatio,
                                            occlusion: occlusion)
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea().onTapGesture { panel = nil }
                if let pendingCapture { review(pendingCapture, layout: layout) }
                else { camera(layout: layout) }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .environment(\.mobileCameraControlRotation, controlRotation)
        .foregroundStyle(.white)
        .tint(MobileTheme.accent)
        .preferredColorScheme(.dark)
        .statusBarHidden(true)
        .onAppear {
            controller.setRoutePolicy(routePolicy)
            controller.setLiveHistogramEnabled(showsHistogram)
            isVisible = true
            updateLevelActivity()
            resumeCameraIfNeeded()
        }
        .onChange(of: routePolicy) { _, policy in controller.setRoutePolicy(policy) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                updateLevelActivity()
                resumeCameraIfNeeded()
            } else {
                panel = nil
                levelModel.setActive(false)
                controller.stop()
            }
        }
        .onChange(of: controller.state) { _, _ in updateLevelActivity() }
        .onChange(of: pendingCapture) { _, _ in updateLevelActivity() }
        .onChange(of: showsGrid) { _, _ in persistGuidePreferences() }
        .onChange(of: showsLevel) { _, _ in
            persistGuidePreferences()
            updateLevelActivity()
        }
        .onChange(of: showsHistogram) { _, value in
            persistGuidePreferences()
            controller.setLiveHistogramEnabled(value)
        }
        .onDisappear {
            isVisible = false
            levelModel.setActive(false)
            controller.stop()
        }
        .sheet(isPresented: $showsSettings) { cameraSettings }
        .sheet(isPresented: $showsOriginalShare) {
            if let pendingCapture { ExportShareSheet(urls: [pendingCapture.fileURL]) }
        }
        .mobileCameraPortraitLayout()
    }

    private var landscapeCamera: Bool {
        // A hinged display or tablet window resizes with the window in both
        // orientations; only ordinary phones keep the gravity-driven logical
        // canvas.
        if layoutPolicy.nativeWindowAxes { return windowSize.width > windowSize.height }
        return MobileCameraOrientation.shared.isLandscape
    }
    private var controlRotation: Angle {
        layoutPolicy.nativeWindowAxes ? .zero : MobileCameraOrientation.shared.controlRotation
    }

    private func camera(layout: MobileCameraLayout) -> some View {
        let rotation = controlRotation
        let landscape = MobileCameraLandscapeLayout(portrait: layout, rotation: rotation,
                                                    native: layoutPolicy.nativeWindowAxes)
        let chromeIdentity = landscapeCamera ? (layoutPolicy.nativeWindowAxes ? 1 : Int(rotation.degrees)) : 0
        // An expanded Duo display keeps its established full-window live
        // surface. A phone or iPad allocates the existing centered photo
        // rectangle so the whole session format fits inside it instead of
        // being cropped to fill the window. The rectangle remains the shared
        // reference for HUD placement and review framing.
        let fullWindowPreview = layoutPolicy.fillsWindowWithPreview
        let livePreviewSize = fullWindowPreview
            ? CGSize(width: layout.fullWidth, height: layout.fullHeight)
            : layout.preview.size
        let livePreviewCenter = fullWindowPreview
            ? CGPoint(x: layout.fullWidth / 2 - layout.safeArea.leading,
                      y: layout.fullHeight / 2 - layout.safeArea.top)
            : CGPoint(x: layout.preview.midX, y: layout.preview.midY)
        return ZStack(alignment: .topLeading) {
            // Keep the actual AV layer outside the transformed UI. Its rotation
            // coordinator remains the sole owner of preview/capture pixel angles.
            viewfinder
                .frame(width: livePreviewSize.width, height: livePreviewSize.height)
                .clipped()
                .contentShape(Rectangle())
                .position(x: livePreviewCenter.x, y: livePreviewCenter.y)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("camera-preview-region")
                .transaction { $0.animation = nil }
            if showsCameraGuides {
                // Framing guides stay in window coordinates: thirds are
                // symmetric under the camera rotation, and the horizon line is
                // measured against the physical window axes. They must not
                // inherit the gravity-driven chrome rotation.
                MobileCameraGuideOverlay(showsGrid: showsGrid, showsLevel: showsLevel,
                                         rollDegrees: levelModel.rollDegrees,
                                         viewingRotationDegrees: rotation.degrees)
                    .frame(width: livePreviewSize.width, height: livePreviewSize.height)
                    .position(x: livePreviewCenter.x, y: livePreviewCenter.y)
            }
            if showsCameraHUD {
                // Keep status controls in their measured safe rectangle. The
                // live image extends behind full-screen chrome only on an
                // expanded display; the ordinary phone HUD shares the photo
                // rectangle.
                let preview = layout.preview
                let swapped = !layoutPolicy.nativeWindowAxes && MobileCameraOrientation.shared.isLandscape
                cameraHUD(size: CGSize(width: swapped ? preview.height : preview.width,
                                       height: swapped ? preview.width : preview.height))
                    .environment(\.mobileCameraControlRotation, .zero)
                    .rotationEffect(rotation)
                    .position(x: preview.midX, y: preview.midY)
            }
            ZStack {
            if landscapeCamera {
                landscapeChrome(layout: landscape)
                    .environment(\.mobileCameraControlRotation, .zero)
                    .frame(width: landscape.width, height: landscape.height)
                    .rotationEffect(rotation)
                    .position(x: layout.width / 2, y: layout.fullHeight / 2 - layout.safeArea.top)
            } else {
                portraitChrome(layout: layout)
            }
            }
            .id(chromeIdentity)
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: chromeIdentity)
        }
        .frame(width: layout.width, height: layout.size.height)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-layout-canvas")
        .accessibilityValue(landscapeCamera ? "landscape" : "portrait")
    }

    private func portraitChrome(layout: MobileCameraLayout) -> some View {
        ZStack(alignment: .topLeading) {
            header.frame(width: layout.chromeWidth, height: 44)
                .position(x: layout.chromeMidX, y: layout.chromeTop + 22)
            if showsLiveHistogram {
                // Top-trailing keeps the plot clear of the focus/metering
                // lock chip, which the HUD draws at the preview's top leading.
                liveHistogramOverlay.position(x: layout.preview.maxX - 12 - 52,
                                              y: layout.preview.minY + 12 + 29)
            }
            parameterPicker.frame(width: layout.parameterWidth, height: 48)
                .position(x: layout.width / 2, y: layout.parameterY)
            shutter.frame(width: layout.width, height: 72)
                .position(x: layout.fullWidth / 2 - layout.safeArea.leading, y: layout.captureY)
            if panel != nil {
                controlPopover(maxHeight: layout.popoverHeight)
                    .frame(width: min(368, layout.width - 28))
                    .transition(.opacity.combined(with: .offset(y: 8)))
                    .position(x: layout.width / 2, y: layout.popoverBottom - min(popoverIdealHeight, layout.popoverHeight) / 2)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: panel)
    }

    private func landscapeChrome(layout: MobileCameraLandscapeLayout) -> some View {
        ZStack(alignment: .topLeading) {
            closeButton.position(x: layout.safeLeft + 30, y: layout.chromeTop + 42)
            cameraPositionButton.position(x: layout.safeLeft + 80, y: layout.chromeTop + 42)
            cameraFormatControl.position(x: layout.width / 2, y: layout.chromeTop + 42)
            flashPicker.position(x: layout.width - layout.gearRight - 89, y: layout.chromeTop + 42)
            Button { panel = nil; showsSettings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 20)).cameraTextOutline().frame(width: 44, height: 44)
            }
            .disabled(takingPhoto).accessibilityLabel("拍摄设置").accessibilityIdentifier("camera-settings")
            .position(x: layout.width - layout.gearRight - 22, y: layout.chromeTop + 42)
            if showsLiveHistogram {
                liveHistogramOverlay.position(x: layout.preview.maxX - 12 - 52,
                                              y: layout.preview.minY + 12 + 29)
            }
            parameterPicker.frame(width: layout.parameterWidth, height: 44)
                .position(x: layout.parameterX, y: layout.parameterY)
            // The very same capture group, turned into its landscape column.
            shutter.frame(width: layout.height, height: 72)
                .environment(\.mobileCameraControlRotation, .degrees(90))
                .rotationEffect(.degrees(-90))
                .position(x: layout.width - layout.captureInset, y: layout.height / 2)
            if panel != nil {
                controlPopover(maxHeight: layout.popoverHeight)
                    .frame(width: min(368, layout.preview.width - 24, layout.width - layout.safeLeft - layout.safeRight - 160))
                    .transition(.opacity.combined(with: .offset(y: 8)))
                    .position(x: layout.width / 2, y: layout.popoverBottom - min(popoverIdealHeight, layout.popoverHeight) / 2)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: panel)
    }

    private var header: some View {
        GeometryReader { geometry in
            ZStack {
                cameraFormatControl.position(x: geometry.size.width <= 330 ? geometry.size.width / 2 - 8 : geometry.size.width / 2, y: 22)
                // Leading order on every width: Close, then the front/rear
                // switch. The format control remains centered so the 44-point
                // switch cannot overlap it or the trailing flash/settings pair.
                cameraPositionButton.position(x: geometry.size.width <= 330 ? 74 : 86, y: 22)
                HStack(spacing: 12) {
                    closeButton
                    Spacer(minLength: 0)
                    flashPicker
                    Button { panel = nil; showsSettings = true } label: {
                        Image(systemName: "gearshape").font(.system(size: 20))
                            .cameraTextOutline().mobileCameraRotatingContent().frame(width: 44, height: 44)
                    }
                    .disabled(takingPhoto)
                    .accessibilityLabel("拍摄设置").accessibilityIdentifier("camera-settings")
                }
                .padding(.horizontal, geometry.size.width <= 330 ? 8 : 12)
            }
        }
    }

    private var closeButton: some View {
        Button { closeCamera() } label: {
            ZStack {
                if reviewAction == .closing {
                    ProgressView().controlSize(.small).tint(.white)
                        .accessibilityIdentifier("camera-review-closing-progress")
                } else {
                    Image(systemName: "xmark").font(.system(size: 18))
                        .cameraTextOutline().mobileCameraRotatingContent()
                }
            }
            .frame(width: 44, height: 44)
        }
        .disabled(takingPhoto)
        .accessibilityLabel(closeAccessibilityLabel)
        .accessibilityIdentifier("camera-close")
    }

    private var closeAccessibilityLabel: String {
        guard pendingCapture != nil else { return "关闭拍摄" }
        return captureWasConfirmed ? "关闭" : "删除这张原片并关闭"
    }

    /// Closing the camera owns the unconfirmed original. There is no recovery
    /// list to park it in, so it is deleted with the screen that showed it; a
    /// confirmed capture is already being saved and is left alone.
    private func closeCamera() {
        guard let pendingCapture, !captureWasConfirmed else {
            isVisible = false
            controller.stop()
            onCancel()
            return
        }
        // An in-flight shutter is not a review yet: close immediately and let
        // the capture task delete its own result when it returns.
        guard reviewAction == nil else { return }
        reviewAction = .closing; localError = nil
        captureTask = Task {
            defer { reviewAction = nil; captureTask = nil }
            do {
                try await controller.discardCapture(pendingCapture)
                self.pendingCapture = nil
                pendingNativePreview = nil
                isVisible = false
                controller.stop()
                onCancel()
            } catch { localError = error.localizedDescription }
        }
    }

    private var currentPosition: MobileCameraPosition {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return resolvedSimulatedCamera.isFront ? .front : .rear }
        #endif
        return controller.position
    }

    private var canSwitchPosition: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return pendingCapture == nil && captureTask == nil && !switchingPosition }
        #endif
        return canAdjust && !switchingPosition
    }

    private var cameraPositionButton: some View {
        Button {
            guard canSwitchPosition else { return }
            #if DEBUG && targetEnvironment(simulator)
            if simulationEnabled {
                let returningToRear = resolvedSimulatedCamera.isFront
                simulatedCamera = returningToRear ? .rearMain : .virtualFront
                if returningToRear && simulatedAspect == .fullSensor { simulatedAspect = .photo }
                panel = nil
                return
            }
            #endif
            let target: MobileCameraPosition = currentPosition == .rear ? .front : .rear
            switchingPosition = true
            panel = nil
            modeNotice = nil
            Task {
                defer { switchingPosition = false }
                await controller.selectPosition(target)
            }
        } label: {
            Image(systemName: currentPosition == .front ? "camera.rotate" : "camera.rotate.fill")
                .font(.system(size: 18))
                .cameraTextOutline().mobileCameraRotatingContent().frame(width: 44, height: 44)
        }
        .disabled(!canSwitchPosition)
        .accessibilityLabel("切换前后置相机")
        .accessibilityValue(currentPosition.title + "相机")
        .accessibilityHint("轻点切换前置和后置")
        .accessibilityIdentifier("camera-position")
    }

    private var flashPicker: some View {
        Button { panel = panel == .flash ? nil : .flash; modeNotice = nil } label: {
            Image(systemName: controller.flash == .off ? "bolt.slash" : (controller.flash == .auto ? "bolt.badge.a" : "bolt.fill"))
                .font(.system(size: 18)).cameraTextOutline().mobileCameraRotatingContent().frame(width: 44, height: 44)
        }
        .disabled(!canAdjust).accessibilityLabel("闪光灯").accessibilityValue(controller.flash.title)
        .accessibilityIdentifier("camera-flash")
    }

    private var flashChoices: some View {
        VStack(spacing: 4) {
            ForEach(MobileCameraFlash.allCases) { flash in
                Button {
                    controller.flash = flash; panel = nil; applyChanges()
                } label: {
                    HStack {
                        Text(flash.title)
                        Spacer()
                        if controller.flash == flash { Image(systemName: "checkmark") }
                    }
                    .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(!controller.capabilities.supportedFlashModes.contains(flash)
                    || (flash != .off && controller.flashUnavailableReason != nil))
                .accessibilityIdentifier("camera-flash-\(flash.rawValue)")
            }
            if let reason = controller.flashUnavailableReason {
                Text(reason).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            }
        }
    }

    @ViewBuilder
    private var cameraFormatControl: some View {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled && resolvedSimulatedCamera.isFront { simulatedFrontCropButton }
        else { resolutionPicker }
        #else
        resolutionPicker
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var simulatedFrontLandscape: Bool {
        simulatedFrontCropOrientation.isLandscape(screenLandscape: landscapeCamera)
    }

    private func setSimulatedFrontCrop(_ orientation: DuoCameraSimulationCropOrientation) {
        simulatedFrontCropOrientation = orientation
        if simulatedAspect == .fullSensor { simulatedAspect = .photo }
    }

    private var simulatedFrontCropButton: some View {
        Button {
            setSimulatedFrontCrop(simulatedFrontLandscape ? .portrait : .landscape)
            panel = nil
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 14))
                VStack(spacing: 1) {
                    Text(simulatedAspect == .fullSensor ? "方形测试" : (simulatedFrontLandscape ? "横向" : "纵向"))
                        .font(.system(size: 13, weight: .medium))
                    Text(simulatedFrontCropOrientation == .automatic ? "随屏幕" : "手动")
                        .font(.system(size: 9, weight: .medium))
                }
            }
            .cameraTextOutline().mobileCameraRotatingContent()
            .frame(minWidth: 72, minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("前摄横纵裁切")
        .accessibilityValue((simulatedAspect == .fullSensor ? "方形测试" : (simulatedFrontLandscape ? "横向" : "纵向"))
            + (simulatedFrontCropOrientation == .automatic ? " · 随屏幕" : " · 手动"))
        .accessibilityHint("轻点切换横向和纵向裁切，长按可恢复跟随屏幕")
        .accessibilityIdentifier("camera-front-crop")
        .contextMenu {
            Button("跟随屏幕方向") { setSimulatedFrontCrop(.automatic) }
                .accessibilityIdentifier("camera-front-crop-reset")
        }
    }

    private var simulatedFrontCropChoices: some View {
        HStack(spacing: 6) {
            ForEach(DuoCameraSimulationCropOrientation.allCases) { orientation in
                Button { setSimulatedFrontCrop(orientation) } label: {
                    Text(orientation.title).font(.system(size: 11))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(simulatedFrontCropOrientation == orientation ? .black : .white)
                        .background(simulatedFrontCropOrientation == orientation ? .white : .white.opacity(0.08), in: Capsule())
                }
                .accessibilityIdentifier("duo-front-crop-" + orientation.rawValue)
                .accessibilityAddTraits(simulatedFrontCropOrientation == orientation ? .isSelected : [])
            }
        }
    }
    #endif

    private var resolutionPicker: some View {
        Button { panel = panel == .resolution ? nil : .resolution; modeNotice = nil } label: {
            HStack(spacing: 4) {
                VStack(spacing: 1) {
                    Text(controller.captureRoute.isRAW ? (controller.rawFormat == .bayer ? "RAW" : "ProRAW") : "JPEG")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    Text(resolutionSummary).font(.system(size: 15, weight: .medium, design: .monospaced))
                }
                .cameraTextOutline()
                if controller.isUpdatingCaptureConfiguration { ProgressView().controlSize(.mini).tint(.white).frame(width: 10, height: 10) }
            }
            .mobileCameraRotatingContent().frame(minWidth: 72, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(!canAdjust || controller.availablePhotoDimensions.isEmpty)
        .accessibilityLabel("拍摄格式与尺寸")
        .accessibilityValue(controller.captureFormatTitle + " · " + (controller.selectedPhotoDimensions?.title ?? "当前镜头不可用"))
        .accessibilityIdentifier("camera-resolution")
    }

    private var resolutionChoices: some View {
        let available = controller.availablePhotoDimensions
        return VStack(spacing: 10) {
            if controller.captureRoute.isRAW { rawFormatChoices }
            ForEach(available) { dimensions in
                Button {
                    modeNotice = nil
                    controller.requestPhotoDimensions(dimensions.id)
                } label: {
                    HStack {
                        Text(dimensions.title)
                        Spacer()
                        if controller.selectedPhotoDimensionsID == dimensions.id { Image(systemName: "checkmark") }
                    }
                    .font(.system(size: 13)).padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(!canAdjust)
                .accessibilityIdentifier("camera-resolution-\(dimensions.id)")
                .accessibilityValue(controller.selectedPhotoDimensionsID == dimensions.id ? "已选择" : "未选择")
                .accessibilityAddTraits(controller.selectedPhotoDimensionsID == dimensions.id ? .isSelected : [])
            }
            if let actual = controller.actualRAWDimensions {
                Text("最近原片：\(actual.title)").font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            }
            if let notice = controller.capabilities.resolutionNotice {
                Text(notice).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            }
        }
    }

    private var previewPortraitAspectRatio: CGFloat {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled {
            // Keep the square sensor's allocation stable while the signal
            // center-crops inside it. A manual crop must not move camera chrome.
            if resolvedSimulatedCamera.isFront { return 1 }
            return 1 / simulatedAspect.landscapeRatio(for: resolvedSimulatedCamera)
        }
        #endif
        return 3 / 4
    }

    #if DEBUG && targetEnvironment(simulator)
    private var resolvedSimulatedCamera: DuoCameraSimulationCamera {
        simulatedCamera.resolved(usesExpandedDisplay: usesExpandedDisplay)
    }
    #endif

    @ViewBuilder
    private var viewfinder: some View {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled {
            DuoCameraSimulationSignal(camera: resolvedSimulatedCamera, aspect: simulatedAspect,
                rotation: controlRotation, landscape: landscapeCamera,
                mirrored: resolvedSimulatedCamera.isFront && mirrorsSimulatedFront,
                cropOrientation: simulatedFrontCropOrientation)
        } else {
            nativeViewfinder
        }
        #else
        nativeViewfinder
        #endif
    }

    private var nativeCameraPreview: some View {
        MobileCameraPreview(session: controller.session, device: controller.currentDevice,
            onFocus: { point in
                panel = nil
                // Focus/metering are not parameters: changing them during the
                // pre-shutter wait would only cancel an already-requested shot.
                guard canAdjust, !controller.isPreparingCapture else { return }
                Task { await controller.setFocusAndMeter(normalized: point) }
            }, onLock: { point in
                panel = nil
                guard canAdjust, !controller.isPreparingCapture else { return }
                Task {
                    await controller.setFocusAndMeter(normalized: point)
                    await controller.lockFocusAndExposure()
                }
            }, onCaptureRotation: { controller.setCaptureRotationAngle($0) },
            videoGravity: layoutPolicy.fillsWindowWithPreview ? .resizeAspectFill : .resizeAspect,
            displayZoomFactor: CGFloat(controller.previewZoomFactor))
            .scaleEffect(controller.previewZoomFactor)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: controller.displayZoomFactor)
    }

    private var nativeViewfinder: some View {
        ZStack {
            Color.black
            #if DEBUG && targetEnvironment(simulator)
            if let simulatedPreview = controller.simulatedPreviewImage {
                CameraFixtureLivePreview(image: simulatedPreview)
                    .scaleEffect(controller.previewZoomFactor)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: controller.displayZoomFactor)
            } else {
                nativeCameraPreview
            }
            #else
            nativeCameraPreview
            #endif
            #if DEBUG && targetEnvironment(simulator)
            if controller.regressionStartupPreviewProbe {
                // An explicitly isolated diagnostic supplies visible stale
                // pixels so a missing restoration cover cannot pass on the
                // Simulator's otherwise black, empty camera session.
                Color(.sRGB, red: 0, green: 1, blue: 0, opacity: 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            #endif
            if controller.state != .running && controller.state != .capturing {
                Color.black
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .onLongPressGesture {}
                    .transition(.identity)
                    .transaction { $0.animation = nil }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("正在恢复相机预览")
                    .accessibilityIdentifier("camera-preview-restoring-cover")
            }
        }
        .accessibilityAction(named: "锁定对焦与测光") {
            guard !controller.isPreparingCapture else { return }
            Task { await controller.lockFocusAndExposure() }
        }
        .accessibilityAction(named: "解除对焦与测光锁定") {
            guard !controller.isPreparingCapture else { return }
            Task { await controller.unlockFocusAndExposure() }
        }
    }

    private var showsCameraHUD: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return false }
        #endif
        return controller.state != .running || controller.isPreparingCapture || controller.isWaitingForExposureStability
            || controller.isFocusLocked || controller.isFocusExposureLocked || errorText != nil
            || captureNotice != nil || exposureNotice != nil
    }

    private var showsCameraGuides: Bool {
        guard controller.state == .running || controller.state == .capturing else { return false }
        return showsGrid || (showsLevel && levelModel.isAvailable)
    }

    private var showsLiveHistogram: Bool {
        showsHistogram && (controller.state == .running || controller.state == .capturing)
    }

    private var liveHistogramOverlay: some View {
        MobileCameraLiveHistogramView(histogram: controller.liveHistogram,
                                      isAvailable: controller.isLiveHistogramAvailable)
    }

    private func cameraHUD(size: CGSize) -> some View {
        ZStack {
            if controller.state != .running && controller.state != .capturing { cameraState }
            if controller.state == .capturing {
                VStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("正在拍摄 \(controller.captureFormatTitle)").font(.system(size: 13))
                }
                .padding(22).background(MobileTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 16))
            } else if controller.isPreparingCapture || controller.isWaitingForExposureStability {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(controller.capturePreparationMessage).font(.system(size: 13))
                        .accessibilityIdentifier("camera-exposure-stability-message")
                    Button("取消拍摄") { controller.cancelExposurePreparation() }
                        .font(.system(size: 12)).frame(minWidth: 88, minHeight: 44)
                        .accessibilityIdentifier("camera-cancel-exposure-wait")
                }
                .padding(16).background(MobileTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityElement(children: .contain).accessibilityIdentifier("camera-exposure-stability")
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .topLeading) {
            if controller.isFocusLocked || controller.isFocusExposureLocked, pendingCapture == nil {
                Button {
                    Task { await controller.unlockFocusAndExposure() }
                } label: {
                    Label(controller.isFocusExposureLocked ? "对焦与测光已锁定" : "对焦已锁定", systemImage: "lock.fill")
                        .font(.system(size: 11, weight: .medium)).padding(9)
                        .background(.black.opacity(0.65), in: Capsule())
                }
                .padding(12).accessibilityIdentifier("camera-ae-af-unlock")
            }
        }
        .overlay(alignment: .bottom) {
            if let message = errorText, controller.state == .running, !takingPhoto {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(MobileTheme.accent)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { self.localError = nil; controller.errorMessage = nil } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭拍摄错误提示")
                }
                .padding(14).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12).padding(.bottom, landscapeCamera ? 68 : 12).accessibilityElement(children: .contain)
                .accessibilityIdentifier("camera-capture-error")
            } else if let message = captureNotice, controller.state == .running, !takingPhoto {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(MobileTheme.accent)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { self.captureNotice = nil } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("关闭拍摄提示")
                }
                .padding(14).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12).padding(.bottom, landscapeCamera ? 68 : 12)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("camera-capture-notice")
            } else if let message = exposureNotice, controller.state == .running, !takingPhoto {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(.white)
                    Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14).background(MobileTheme.raised, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12).padding(.bottom, landscapeCamera ? 68 : 12)
                .accessibilityElement(children: .combine).accessibilityIdentifier("camera-exposure-notice")
            }
        }
    }

    private var cameraState: some View {
        VStack(spacing: 14) {
            if controller.state == .requestingPermission || controller.state == .configuring || controller.state == .idle {
                ProgressView().tint(.white)
                    .accessibilityLabel(controller.state == .requestingPermission ? "正在请求相机访问" : "正在恢复相机预览")
                    .accessibilityIdentifier("camera-state-loading")
            } else {
                Image(systemName: controller.state == .interrupted ? "pause.circle" : "camera.fill")
                    .font(.system(size: 32)).foregroundStyle(MobileTheme.secondary)
                Text(errorText ?? (controller.state == .interrupted ? "拍摄暂时中断" : "此设备暂不支持拍摄"))
                    .multilineTextAlignment(.center)
                Button("重新连接相机") { localError = nil; Task { await controller.start() } }
                    .buttonStyle(MobileSecondaryButtonStyle())
                    .accessibilityIdentifier("camera-reconnect")
                if AVCaptureDevice.authorizationStatus(for: .video) == .denied {
                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .accessibilityIdentifier("camera-open-system-settings")
                }
            }
        }
        .font(.system(size: 13)).padding(24).frame(maxWidth: 340)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-state-message")
    }

    private var popoverIdealHeight: CGFloat {
        switch panel {
        case .parameter(.whiteBalance): controller.whiteBalanceSelection == .manual ? (landscapeCamera ? 236 : 316) : 176
        case .parameter(.aperture): controller.mode == .shutterPriority && controller.capabilities.variableAperture ? 192 : 152
        case .parameter(.shutter): controller.exposurePolicy.automaticShutter ? 148 : 168
        case .parameter(.iso): controller.mode == .shutterPriority && !controller.exposurePolicy.canAdjustExposureBias ? 236 : ((controller.mode == .aperturePriority || controller.mode == .shutterPriority) ? 204 : 152)
        case .parameter(.exposure): 164
        case .mode: controlNotice == nil ? 144 : 200
        case .flash: 224
        case .resolution: min(360, CGFloat(max(1, controller.availablePhotoDimensions.count)) * 48 + 208)
        case .lens: lensPickerHeight
        case nil: 0
        }
    }

    private var lensPickerHeight: CGFloat {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return resolvedSimulatedCamera.isFront ? 254 : 200 }
        #endif
        return (controller.selectedZoom?.framingZoomFactor ?? 1) > 1 ? 112 : 80
    }

    private var controlNotice: String? {
        modeNotice ?? (controller.state == .running ? errorText : nil)
    }

    private var panelReadout: String? {
        guard case .parameter(let value) = panel else { return nil }
        return parameterSummary(value)
    }

    private func controlPopover(maxHeight: CGFloat) -> some View {
        Group {
            if panel == .lens { lensPicker }
            else {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(panel == .parameter(.exposure) && !controller.exposurePolicy.canAdjustExposureBias ? "测光" : (panel?.title ?? ""))
                                .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.58))
                            if let panelReadout {
                                Text(panelReadout).font(.system(size: 24, weight: .medium, design: .monospaced))
                                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .mobileCameraRotatingContent()
                        Spacer(minLength: 8)
                        Button { panel = nil; modeNotice = nil } label: {
                            Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                                .mobileCameraRotatingContent().frame(width: 44, height: 44)
                                .background(.white.opacity(0.06), in: Circle())
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("收起调节").accessibilityIdentifier("camera-parameter-close")
                    }
                    ScrollView(.vertical) {
                        VStack(spacing: 10) {
                            switch panel {
                            case .parameter: parameterControls
                            case .mode: modePicker
                            case .flash: flashChoices
                            case .resolution: resolutionChoices
                            case .lens, nil: EmptyView()
                            }
                            if let notice = controlNotice {
                                Text(notice).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                                    .fixedSize(horizontal: false, vertical: true).mobileCameraRotatingContent()
                                    .accessibilityIdentifier("camera-control-notice")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .clipped()
                }
                .padding(16)
            }
        }
        .frame(height: min(popoverIdealHeight, maxHeight))
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.black.opacity(0.3)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.white.opacity(0.09), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.22), radius: 22, y: 8)
        .tint(.white)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain).accessibilityIdentifier("camera-parameter-controls")
    }

    @ViewBuilder
    private var lensPicker: some View {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { simulationLensPicker }
        else { nativeLensPicker }
        #else
        nativeLensPicker
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var simulationLensPicker: some View {
        ScrollView(.vertical) {
            VStack(spacing: 10) {
                HStack {
                    Text("Duo 模拟摄像头").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Button { panel = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("收起镜头").accessibilityIdentifier("camera-parameter-close")
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(DuoCameraSimulationCamera.allCases) { camera in
                            Button {
                                simulatedCamera = camera
                                if !camera.isFront && simulatedAspect == .fullSensor { simulatedAspect = .photo }
                            } label: {
                                Text(camera.title).font(.system(size: 11, weight: .medium))
                                    .frame(minWidth: 74, minHeight: 44)
                                    .foregroundStyle(simulatedCamera == camera ? .black : .white)
                                    .background(simulatedCamera == camera ? .white : .white.opacity(0.08), in: Capsule())
                            }
                            .accessibilityIdentifier("duo-simulation-camera-" + camera.rawValue)
                            .accessibilityAddTraits(simulatedCamera == camera ? .isSelected : [])
                        }
                    }
                }.accessibilityIdentifier("duo-simulation-cameras")
                HStack(spacing: 6) {
                    ForEach(DuoCameraSimulationAspect.allCases.filter { resolvedSimulatedCamera.isFront || $0 != .fullSensor }) { aspect in
                        Button { simulatedAspect = aspect } label: {
                            Text(aspect.title).font(.system(size: 11))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(simulatedAspect == aspect ? .black : .white)
                                .background(simulatedAspect == aspect ? .white : .white.opacity(0.08), in: Capsule())
                        }
                        .accessibilityIdentifier("duo-simulation-aspect-" + aspect.rawValue)
                        .accessibilityAddTraits(simulatedAspect == aspect ? .isSelected : [])
                    }
                }
                if resolvedSimulatedCamera.isFront {
                    simulatedFrontCropChoices
                    Toggle("镜像前摄预览", isOn: $mirrorsSimulatedFront)
                        .font(.system(size: 12)).accessibilityIdentifier("duo-simulation-mirror")
                }
            }.padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .mobileCameraRotatingContent()
    }
    #endif

    private var nativeLensPicker: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(controller.zoomOptions) { option in
                            Button {
                                guard !selectingZoom else { return }
                                selectingZoom = true; modeNotice = nil
                                Task {
                                    defer { selectingZoom = false }
                                    controller.flushLiveSettings()
                                    await controller.selectZoom(option.id)
                                }
                            } label: {
                                Text(option.title).font(.system(size: 14, weight: .semibold, design: .monospaced))
                                    .mobileCameraRotatingContent().frame(minWidth: 44, minHeight: 44)
                                    .foregroundStyle(controller.selectedZoomID == option.id ? .black : .white)
                                    .background(controller.selectedZoomID == option.id ? .white : .white.opacity(0.06), in: Circle())
                            }
                            .disabled(!canAdjust)
                            .accessibilityIdentifier("camera-zoom-\(option.id)")
                            .accessibilityAddTraits(controller.selectedZoomID == option.id ? .isSelected : [])
                        }
                    }.padding(2)
                }
                Button { panel = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .mobileCameraRotatingContent().frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("收起倍率").accessibilityIdentifier("camera-parameter-close")
            }
            if let zoom = controller.selectedZoom, zoom.framingZoomFactor > 1 {
                Text("取景裁切 · 完整 RAW 原片保留")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.62)).mobileCameraRotatingContent()
                    .accessibilityIdentifier("camera-zoom-framing-note")
            }
            if let error = controller.errorMessage {
                Text(error).font(.system(size: 10)).foregroundStyle(MobileTheme.accent).lineLimit(2)
            }
        }.padding(12)
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(MobileCameraMode.allCases.filter { $0 != .aperturePriority || controller.capabilities.variableAperture }) { mode in
                let supported = controller.supportedModes.contains(mode)
                Button {
                    guard supported else {
                        modeNotice = controller.disabledReason(for: mode) ?? "此镜头不支持此曝光模式"
                        return
                    }
                    modeNotice = nil
                    if controller.mutateExposure(.mode(mode)) { panel = nil; applyChanges() }
                    else { modeNotice = controller.errorMessage }
                } label: {
                    Text(mode == .auto ? "AUTO" : mode.title)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .mobileCameraRotatingContent()
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(controller.mode == mode ? MobileTheme.background : (supported ? MobileTheme.text : MobileTheme.secondary.opacity(0.5)))
                        .background(controller.mode == mode ? .white : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .disabled(!canAdjust)
                .accessibilityLabel(mode.detail)
                .accessibilityValue(supported ? (controller.mode == mode ? "已选择" : "可用") : (controller.disabledReason(for: mode) ?? "不可用"))
                .accessibilityIdentifier("camera-mode-\(mode.rawValue)")
                .accessibilityAddTraits(controller.mode == mode ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.05), in: Capsule())
    }

    private var parameterPicker: some View {
        HStack(spacing: 4) {
            ForEach(MobileCameraParameter.allCases) { value in
                Button {
                    let next = MobileCameraPanel.parameter(value)
                    panel = panel == next ? nil : next
                    parameter = value; modeNotice = nil
                } label: {
                    Text(parameterCaption(value))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .cameraTextOutline()
                        .mobileCameraRotatingContent()
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(panel == .parameter(value) ? MobileTheme.accent : .white)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            Capsule().fill(panel == .parameter(value) ? MobileTheme.accent : .clear)
                                .frame(width: 14, height: 2).padding(.bottom, 4)
                        }
                }
                .accessibilityLabel(value.rawValue).accessibilityValue(parameterSummary(value))
                .accessibilityIdentifier("camera-parameter-\(value.id)")
            }
        }
    }

    @ViewBuilder private var parameterControls: some View {
        switch parameter {
        case .whiteBalance: whiteBalanceControls
        case .aperture: apertureControls
        case .shutter: shutterControls
        case .iso: isoControls
        case .exposure: exposureControls
        }
    }

    private var whiteBalanceControls: some View {
        VStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                whiteBalanceChoices
                ScrollView(.horizontal, showsIndicators: false) {
                    whiteBalanceChoices.fixedSize(horizontal: true, vertical: false)
                }
                .frame(height: 44)
                .scrollBounceBehavior(.basedOnSize)
            }
            Text(controller.whiteBalanceSelection.title)
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                .mobileCameraRotatingContent()
                .frame(maxWidth: .infinity, alignment: .leading)
            if controller.whiteBalanceSelection == .manual {
                (landscapeCamera ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(spacing: 12))) {
                    valueSlider("色温", value: floatBinding(\.whiteBalanceTemperature), range: 2000...10000,
                        display: "\(Int(controller.whiteBalanceTemperature)) K", id: "camera-wb-temperature")
                    valueSlider("色调", value: floatBinding(\.whiteBalanceTint), range: -150...150,
                        display: String(format: "%+.0f", controller.whiteBalanceTint), id: "camera-wb-tint")
                }
            } else if !controller.capabilities.manualWhiteBalance {
                Text("此镜头仅支持自动白平衡")
                    .font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            }
        }
    }

    private var whiteBalanceChoices: some View {
        HStack(spacing: 4) {
            ForEach(MobileCameraWhiteBalanceSelection.allCases) { selection in
                let selected = controller.whiteBalanceSelection == selection
                Button {
                    if controller.selectWhiteBalance(selection) { applyChanges() }
                } label: {
                    Image(systemName: selection.symbol)
                        .font(.system(size: 22, weight: .regular))
                        .mobileCameraRotatingContent()
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? .black : .white.opacity(0.6))
                        .background {
                            if selected { Circle().fill(.white).frame(width: 44, height: 44) }
                        }
                        .contentShape(Rectangle())
                }
                .disabled(!canAdjust || (selection != .auto && !controller.capabilities.manualWhiteBalance))
                .accessibilityLabel(selection.title + "白平衡")
                .accessibilityIdentifier(selection.accessibilityID)
                .accessibilityValue(selected ? "已选择" : "未选择")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var apertureControls: some View {
        let policy = controller.exposurePolicy
        return VStack(spacing: 8) {
            if controller.mode == .shutterPriority && controller.capabilities.variableAperture {
                automaticSelector(automatic: policy.automaticAperture, automaticAvailable: policy.automaticApertureAvailable,
                    fixedAvailable: policy.fixedApertureAvailable, id: "camera-aperture") {
                    changeExposure(.automaticAperture($0))
                }
            }
            if policy.canAdjustAperture {
                stopSlider("光圈", value: { Double(controller.aperture) }, stops: controller.availableApertureStops.map(Double.init),
                    display: apertureText(controller.aperture), id: "camera-aperture-slider") {
                    changeExposure(.aperture(Float($0)))
                }
            } else {
                readOnlyControl(controller.capabilities.variableAperture ? "自动光圈" : "固定光圈",
                    detail: controller.capabilities.variableAperture ? "由当前曝光档位自动控制" : "此镜头的物理光圈不可调节", id: "camera-aperture-readout")
            }
        }
    }

    private var shutterControls: some View {
        let policy = controller.exposurePolicy
        return VStack(spacing: 8) {
            if policy.canAdjustShutter {
                stopSlider("快门", value: { controller.shutterSeconds }, stops: controller.availableShutterStops,
                    display: shutterText(controller.shutterSeconds), id: "camera-shutter-slider") {
                    changeExposure(.shutter($0))
                }
            } else {
                readOnlyControl("自动快门", detail: controller.mode == .aperturePriority ? "A 档根据光圈、ISO 与 EV 自动选择快门" : "由相机自动曝光控制", id: "camera-shutter-auto-readout")
            }
        }
    }

    private var isoControls: some View {
        let policy = controller.exposurePolicy
        return VStack(spacing: 8) {
            if controller.mode == .aperturePriority || controller.mode == .shutterPriority {
                automaticSelector(automatic: policy.automaticISO, automaticAvailable: policy.automaticISOAvailable,
                    fixedAvailable: policy.fixedISOAvailable, id: "camera-iso") { changeExposure(.automaticISO($0)) }
            }
            if policy.canAdjustISO {
                stopSlider("ISO", value: { Double(controller.iso) }, stops: controller.availableISOStops.map(Double.init),
                    display: "\(Int(controller.iso))", id: "camera-iso-slider") {
                    changeExposure(.iso(Float($0)))
                }
                if controller.mode == .shutterPriority && !policy.canAdjustExposureBias {
                    Text("固定光圈、快门和 ISO · EV 仅显示测光")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        .mobileCameraRotatingContent()
                        .accessibilityIdentifier("camera-s-fixed-metering-notice")
                }
            } else if controller.mode != .aperturePriority && controller.mode != .shutterPriority {
                readOnlyControl("自动 ISO", detail: "由当前曝光档位自动控制", id: "camera-iso-readout")
            } else {
                Text("ISO 随测光自动调整").font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var exposureControls: some View {
        VStack(spacing: 10) {
            if controller.exposurePolicy.canAdjustExposureBias {
                valueSlider("曝光补偿", value: Binding(get: { Double(controller.exposureBias) }, set: { changeExposure(.exposureBias(Float($0))) }),
                    range: Double(controller.capabilities.exposureBiasRange.lowerBound)...Double(controller.capabilities.exposureBiasRange.upperBound),
                    display: String(format: "%+.1f EV", controller.exposureBias), id: "camera-ev-slider",
                    resetsTo: 0, accessibilityValueText: { String(format: "%+.1f EV", $0) })
            } else {
                HStack(spacing: 0) {
                    ForEach(-3...3, id: \.self) { tick in
                        Text(tick > 0 ? "+\(tick)" : "\(tick)").font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(abs(Double(tick) - Double(controller.actualMeteringOffset)) < 0.6 ? .white : .white.opacity(0.3))
                            .frame(maxWidth: .infinity, minHeight: 24)
                    }
                }
                Text(controller.mode == .shutterPriority ? "测光偏差 · S 档固定 ISO，光圈与快门保持固定" : "测光偏差 · M 档保持光圈、快门和 ISO 固定")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                    .accessibilityIdentifier("camera-ev-meter")
            }
        }
    }

    private func automaticSelector(automatic: Bool, automaticAvailable: Bool, fixedAvailable: Bool, id: String,
                                   change: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 4) {
            ForEach([true, false], id: \.self) { value in
                Button { change(value) } label: {
                    Text(value ? "自动" : "固定").font(.system(size: 12, weight: .medium))
                        .mobileCameraRotatingContent().frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(value == automatic ? .black : .white.opacity(0.6))
                        .background(value == automatic ? .white : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .disabled(!canAdjust || !(value ? automaticAvailable : fixedAvailable))
                .accessibilityIdentifier(id + (value ? "-auto" : "-fixed"))
                .accessibilityValue(value == automatic ? "已选择" : "未选择")
                .accessibilityAddTraits(value == automatic ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.05), in: Capsule())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: automatic)
    }

    private func readOnlyControl(_ title: String, detail: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "a.circle").font(.system(size: 12, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
        }
        .mobileCameraRotatingContent().frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityIdentifier(id)
    }

    private func changeExposure(_ mutation: MobileCameraExposureMutation) {
        guard canAdjust else { return }
        if controller.mutateExposure(mutation) { modeNotice = nil; applyChanges() }
        else { modeNotice = controller.errorMessage }
    }

    private var shutter: some View {
        GeometryReader { geometry in
            ZStack {
                Button {
                    panel = panel == .lens ? nil : .lens
                    modeNotice = nil
                } label: {
                    Text(lensSummary).font(.system(size: 14, weight: .medium))
                        .cameraTextOutline().mobileCameraRotatingContent().frame(width: 44, height: 49)
                        .background(.white.opacity(0.06), in: Capsule())
                }
                .disabled(!canChooseLens)
                .position(x: geometry.size.width / 2 - 88.5, y: 35.5)
                .accessibilityLabel("选择倍率").accessibilityValue(lensSummary)
                .accessibilityIdentifier("camera-lens-picker")
                Button(action: takePhoto) {
                    ZStack {
                        Circle().strokeBorder(.white, lineWidth: 2.5).frame(width: 72, height: 72)
                        Circle().fill(.white).frame(width: 58, height: 58)
                        if takingPhoto || controller.isPreparingCapture { ProgressView().tint(.black) }
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canAdjust || !controller.isCaptureSupported || captureTask != nil)
                .position(x: geometry.size.width / 2 + 3.5, y: 36)
                .accessibilityLabel(controller.captureRoute.isRAW ? "拍摄 RAW" : "拍摄 JPEG")
                .accessibilityIdentifier("camera-capture")
                .accessibilityValue(controller.isPreparingCapture ? controller.capturePreparationMessage
                    : (controller.isCaptureSupported ? "就绪" : "当前镜头不可用"))
                Button {
                    panel = panel == .mode ? nil : .mode
                    modeNotice = nil
                } label: {
                    HStack(spacing: 5) {
                        Text(controller.mode == .auto ? "AUTO" : controller.mode.title)
                            .font(.system(size: controller.mode == .auto ? 12 : 20, weight: .medium, design: .monospaced))
                            .lineLimit(1).minimumScaleFactor(0.7)
                        Image(systemName: "chevron.down").font(.system(size: 8))
                    }
                    .cameraTextOutline().mobileCameraRotatingContent().frame(width: 44, height: 72)
                    .contentShape(Rectangle())
                }
                .disabled(!canAdjust)
                .position(x: geometry.size.width / 2 + 99.5, y: 35)
                .accessibilityLabel("曝光模式").accessibilityValue(controller.mode == .auto ? "AUTO" : controller.mode.title)
                .accessibilityIdentifier("camera-mode-picker")
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("camera-shutter-row")
    }

    private var canChooseLens: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return true }
        #endif
        return canAdjust && !controller.zoomOptions.isEmpty
    }

    private var lensSummary: String {
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return simulatedCamera.shortTitle }
        #endif
        return controller.selectedZoom?.title ?? "—×"
    }

    private func parameterCaption(_ value: MobileCameraParameter) -> String {
        switch value {
        case .whiteBalance: controller.whiteBalanceAuto ? "WB" : parameterSummary(value)
        case .iso: "ISO " + parameterSummary(value)
        case .exposure: (controller.exposurePolicy.canAdjustExposureBias ? "EV " : "测光 ") + parameterSummary(value)
        default: parameterSummary(value)
        }
    }

    private func review(_ capture: MobileStagedCapture, layout: MobileCameraLayout) -> some View {
        let rotation = controlRotation
        let landscape = MobileCameraLandscapeLayout(portrait: layout, rotation: rotation,
                                                    native: layoutPolicy.nativeWindowAxes)
        let nativePreview = pendingNativePreview.flatMap { $0.captureID == capture.id ? $0 : nil }
        return ZStack(alignment: .topLeading) {
            MobileCaptureReviewPreview(capture: capture, nativePreview: nativePreview, work: previewWork)
                .id(capture.id)
                .frame(width: layout.preview.width, height: layout.preview.height)
                .position(x: layout.preview.midX, y: layout.preview.midY)
            if landscapeCamera {
                reviewLandscapeChrome(capture, layout: landscape)
                    .environment(\.mobileCameraControlRotation, .zero)
                    .frame(width: landscape.width, height: landscape.height)
                    .rotationEffect(rotation)
                    .position(x: layout.width / 2, y: layout.fullHeight / 2 - layout.safeArea.top)
            } else {
                reviewPortraitChrome(capture, layout: layout)
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("camera-review-state")
    }

    private var reviewTitle: some View {
        Text("确认照片").font(.system(size: 15, weight: .medium))
            .cameraTextOutline().mobileCameraRotatingContent()
    }

    private func reviewShareButton(_ capture: MobileStagedCapture) -> some View {
        Button { showsOriginalShare = true } label: {
            Image(systemName: "square.and.arrow.up").font(.system(size: 18))
                .cameraTextOutline().mobileCameraRotatingContent()
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .disabled(takingPhoto)
        .accessibilityLabel(captureSourceFormat(capture) == .jpeg ? "分享 JPEG 原片" : "分享 DNG 原片")
        .accessibilityIdentifier("camera-share-original")
    }

    private func reviewPortraitChrome(_ capture: MobileStagedCapture, layout: MobileCameraLayout) -> some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                reviewTitle
                HStack { closeButton; Spacer(); reviewShareButton(capture) }.padding(.horizontal, 12)
            }
            .frame(width: layout.chromeWidth, height: 44)
                .position(x: layout.chromeMidX, y: layout.chromeTop + 22)
            reviewReadout(capture, compact: false)
                .frame(width: layout.width - 32, height: 48)
                .position(x: layout.width / 2, y: layout.parameterY)
            reviewCaptureControls(capture)
                .frame(width: layout.width, height: 72)
                .position(x: layout.fullWidth / 2 - layout.safeArea.leading, y: layout.captureY)
            if let localError {
                reviewError(localError).frame(width: min(360, layout.preview.width - 24))
                    .position(x: layout.preview.midX, y: layout.preview.minY + 36)
            } else if let notice = captureNotice {
                reviewNotice(notice).frame(width: min(360, layout.preview.width - 24))
                    .position(x: layout.preview.midX, y: layout.preview.minY + 36)
            }
        }
    }

    private func reviewLandscapeChrome(_ capture: MobileStagedCapture, layout: MobileCameraLandscapeLayout) -> some View {
        ZStack(alignment: .topLeading) {
            closeButton.position(x: layout.safeLeft + 30, y: layout.chromeTop + 42)
            reviewTitle.position(x: layout.width / 2, y: layout.chromeTop + 42)
            reviewShareButton(capture).position(x: layout.width - layout.gearRight - 22, y: layout.chromeTop + 42)
            reviewReadout(capture, compact: true)
                .frame(width: layout.parameterWidth, height: 44)
                .position(x: layout.parameterX, y: layout.parameterY)
            reviewCaptureControls(capture)
                .frame(width: layout.height, height: 72)
                .environment(\.mobileCameraControlRotation, .degrees(90))
                .rotationEffect(.degrees(-90))
                .position(x: layout.width - layout.captureInset, y: layout.height / 2)
            if let localError {
                reviewError(localError).frame(width: min(360, layout.preview.width - 24))
                    .position(x: layout.preview.midX, y: max(96, layout.preview.minY + 36))
            } else if let notice = captureNotice {
                reviewNotice(notice).frame(width: min(360, layout.preview.width - 24))
                    .position(x: layout.preview.midX, y: max(96, layout.preview.minY + 36))
            }
        }
    }

    private func reviewReadout(_ capture: MobileStagedCapture, compact: Bool) -> some View {
        VStack(spacing: 3) {
            Text(captureFormat(capture)).font(.system(size: compact ? 10 : 12)).lineLimit(1).minimumScaleFactor(0.7)
            Text(captureReadout(capture)).font(.system(size: compact ? 9 : 10, design: .monospaced))
                .foregroundStyle(MobileTheme.secondary).lineLimit(1).minimumScaleFactor(0.7)
            Text((capture.metadata.framingZoomFactor ?? 1) > 1
                ? "\(captureSourceFormat(capture).displayName) 保留完整画面，调色使用取景裁切"
                : (capture.saveToPhotos ? "确认后另存系统相册" : "确认后保存到 FilmSim"))
                .font(.system(size: compact ? 8 : 9)).foregroundStyle(MobileTheme.secondary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .cameraTextOutline().mobileCameraRotatingContent()
        .accessibilityElement(children: .combine).accessibilityIdentifier("camera-review-readout")
    }

    private func reviewError(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundStyle(.white)
            .lineLimit(3).multilineTextAlignment(.center).padding(10)
            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
            .mobileCameraRotatingContent()
            .accessibilityIdentifier("camera-review-error")
    }

    private func reviewNotice(_ message: String) -> some View {
        Text(message).font(.system(size: 11)).foregroundStyle(MobileTheme.secondary)
            .lineLimit(3).multilineTextAlignment(.center).padding(10)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 12))
            .mobileCameraRotatingContent()
            .accessibilityIdentifier("camera-review-notice")
    }

    private func reviewCaptureControls(_ capture: MobileStagedCapture) -> some View {
        GeometryReader { geometry in
            ZStack {
                Button(action: retake) {
                    VStack(spacing: 3) {
                        if reviewAction == .retaking {
                            ProgressView().controlSize(.mini).tint(.white)
                                .accessibilityIdentifier("camera-review-retaking-progress")
                        }
                        Text(reviewAction == .retaking ? "重拍中" : "重拍")
                            .font(.system(size: reviewAction == .retaking ? 11 : 14, weight: .medium))
                    }
                    .mobileCameraRotatingContent().frame(width: 44, height: 49)
                    .background(.white.opacity(0.06), in: Capsule()).contentShape(Rectangle())
                }
                .disabled(takingPhoto || captureWasConfirmed).buttonStyle(.plain)
                .position(x: geometry.size.width / 2 - 88.5, y: 35.5)
                .accessibilityLabel("重拍").accessibilityValue(reviewAction == .retaking ? "重拍中" : "就绪")
                .accessibilityIdentifier("camera-review-retake")
                Button(action: finishPendingCapture) {
                    ZStack {
                        Circle().fill(.green.opacity(0.12))
                        Circle().strokeBorder(.green, lineWidth: 2.5)
                        if reviewAction == .saving {
                            ProgressView().tint(.green).accessibilityIdentifier("camera-review-saving-progress")
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.green).mobileCameraRotatingContent()
                        }
                    }
                    .frame(width: 72, height: 72).contentShape(Circle())
                }
                .disabled(takingPhoto).buttonStyle(.plain)
                .position(x: geometry.size.width / 2 + 3.5, y: 36)
                .accessibilityLabel(captureWasConfirmed && localError != nil ? "重试保存并编辑" : "保存并编辑")
                .accessibilityValue(reviewAction == .saving ? "保存中" : "就绪")
                .accessibilityIdentifier("camera-review-confirm")
                .accessibilityHint(capture.saveToPhotos ? "确认后保存到 FilmSim 并另存系统相册" : "确认后保存到 FilmSim")
            }
        }
    }

    private func captureSourceFormat(_ capture: MobileStagedCapture) -> MobileCaptureSourceFormat {
        capture.metadata.sourceFormat ?? .raw
    }

    private func captureFormat(_ capture: MobileStagedCapture) -> String {
        let m = capture.metadata
        let source = captureSourceFormat(capture)
        let format = source.isRAW
            ? (m.rawFormat == MobileCameraRAWFormat.appleProRAW.rawValue ? "Apple ProRAW" : "标准 RAW")
            : "JPEG"
        let container = source.isRAW ? "DNG" : "JPG"
        if let w = m.pixelWidth, let h = m.pixelHeight {
            return "\(format) · \(Int(Double(w) * Double(h) / 1_000_000)) MP · \(container)"
        }
        return "\(format) · \(container)"
    }

    private func captureReadout(_ capture: MobileStagedCapture) -> String {
        let m = capture.metadata
        var values = [m.actualAperture.map(apertureText), m.actualShutterSeconds.map(shutterText),
                      m.actualISO.map { "ISO \(Int($0))" }].compactMap { $0 }
        if let framing = m.framingZoomFactor, framing > 1 {
            values.append("\(String(format: "%g", m.displayZoomFactor ?? framing))× 取景裁切")
        }
        return values.joined(separator: "   ")
    }

    private var cameraSettings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("确认后另存原片到系统相册", isOn: $saveOriginalsToPhotos)
                        .accessibilityIdentifier("camera-autosave-originals")
                } header: {
                    Text("原片")
                } footer: {
                    Text("确认保存后，原片会存入 FilmSim；开启此项还会另存系统相册。此设置不影响成片导出。")
                }
                Section {
                    Toggle("记住拍摄设置", isOn: $rememberCameraSettings)
                        .accessibilityIdentifier("camera-remember-settings")
                } header: {
                    Text("拍摄行为")
                } footer: {
                    Text("开启后，下次打开拍摄会恢复上次的档位、曝光和闪光灯设置；关闭时每次新打开恢复 AUTO、自动 ISO/光圈和闪光灯关闭。镜头、RAW 格式、尺寸与白平衡仍按现有机制保留。")
                }
                Section {
                    Toggle("九宫格", isOn: $showsGrid)
                        .accessibilityIdentifier("camera-shows-grid")
                    Toggle("水平仪", isOn: $showsLevel)
                        .accessibilityIdentifier("camera-shows-level")
                    Toggle("直方图", isOn: $showsHistogram)
                        .accessibilityIdentifier("camera-shows-histogram")
                } header: {
                    Text("取景辅助")
                }
            }
            .scrollContentBackground(.hidden).background(MobileTheme.background)
            .navigationTitle("拍摄设置").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { showsSettings = false } } }
        }
        .tint(MobileTheme.accent).preferredColorScheme(.dark)
        .onChange(of: saveOriginalsToPhotos) { _, value in
            #if DEBUG && targetEnvironment(simulator)
            if simulationEnabled { return }
            #endif
            var preferences = MobileCapturePreferences.load()
            preferences.saveOriginalsToPhotos = value
            preferences.save()
        }
        .onChange(of: rememberCameraSettings) { _, value in
            var preferences = MobileCapturePreferences.load()
            preferences.rememberCameraSettings = value
            preferences.save()
        }
    }

    private var rawFormatChoices: some View {
        HStack(spacing: 4) {
            ForEach(controller.capabilities.rawFormats) { format in
                Button {
                    modeNotice = nil
                    controller.requestRAWFormat(format)
                } label: {
                    Text(format == .bayer ? "RAW" : "ProRAW")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .mobileCameraRotatingContent()
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(controller.rawFormat == format ? .black : .white.opacity(0.65))
                        .background(controller.rawFormat == format ? .white : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .disabled(!canAdjust)
                .accessibilityLabel(format.title)
                .accessibilityIdentifier("camera-raw-format-\(format.rawValue)")
                .accessibilityValue(controller.rawFormat == format ? "已选择" : "未选择")
                .accessibilityAddTraits(controller.rawFormat == format ? .isSelected : [])
            }
        }
        .padding(3).background(.white.opacity(0.05), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-raw-format")
    }

    private var sliderTicks: some View {
        HStack(spacing: 0) {
            ForEach(0..<9) { index in
                Rectangle().fill(.white.opacity(0.14)).frame(width: 1, height: index % 2 == 0 ? 7 : 4)
                    .frame(maxWidth: .infinity)
            }
        }.padding(.horizontal, 5).offset(y: 16).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func sliderLimitRow(_ lower: String, _ upper: String) -> some View {
        HStack {
            Text(lower)
            Spacer()
            Text(upper)
        }.font(.system(size: 9, design: .monospaced)).foregroundStyle(.white.opacity(0.35))
    }

    private func valueSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, display: String, id: String,
                             resetsTo resetValue: Double? = nil,
                             accessibilityValueText: ((Double) -> String)? = nil) -> some View {
        let whiteBalance = id.hasPrefix("camera-wb-")
        let binding = Binding(get: { value.wrappedValue }, set: {
            value.wrappedValue = $0
            controller.noteLiveSettingsInput()
        })
        return VStack(spacing: 4) {
            if whiteBalance {
                HStack {
                    Text(title).foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text(display).monospacedDigit()
                }.font(.system(size: 11)).mobileCameraRotatingContent()
            }
            ZStack {
                sliderTicks
                if let resetValue {
                    // The EV rail is the one camera slider with a reset target:
                    // double-tapping its knob returns exposure compensation to
                    // 0 EV. It reuses the editor's thumb-only reset gesture and
                    // keeps the system track tap this rail had before.
                    MobileSliderControl(title: title, value: binding, range: range,
                                        defaultValue: resetValue, decimals: 1, suffix: "", displayScale: 1,
                                        onEditingChanged: { editing in
                                            if editing { controller.beginLiveSettingsInteraction() }
                                            else { controller.endLiveSettingsInteraction() }
                                        },
                                        minimumTrackTint: .white,
                                        maximumTrackTint: UIColor.white.withAlphaComponent(0.1),
                                        accessibilityIdentifier: id,
                                        accessibilityValueText: accessibilityValueText,
                                        allowsTrackTap: true)
                        .frame(minHeight: 44)
                        .disabled(!canAdjust || range.upperBound <= range.lowerBound)
                } else {
                    Slider(value: binding, in: range.upperBound > range.lowerBound ? range : range.lowerBound...(range.lowerBound + 0.001),
                           onEditingChanged: { editing in
                               if editing { controller.beginLiveSettingsInteraction() }
                               else { controller.endLiveSettingsInteraction() }
                           })
                        .tint(.white).frame(minHeight: 44)
                        .disabled(!canAdjust || range.upperBound <= range.lowerBound)
                        .accessibilityLabel(title).accessibilityValue(display).accessibilityIdentifier(id)
                }
            }
            if !whiteBalance {
                sliderLimitRow(sliderLimit(range.lowerBound, id: id), sliderLimit(range.upperBound, id: id))
            }
        }
    }

    private func sliderLimit(_ value: Double, id: String) -> String {
        switch id {
        case "camera-shutter-slider": shutterText(pow(2, value))
        case "camera-iso-slider": String(Int(pow(2, value)))
        case "camera-aperture-slider": apertureText(Float(value))
        default: String(format: "%+.0f", value)
        }
    }

    /// Exposure sliders move between real stops. The index is the slider value,
    /// so a drag cannot manufacture an arbitrary ISO/shutter/f-number between
    /// two settings and the setter is not replayed for an unchanged stop.
    private func stopSlider(_ title: String, value: @escaping () -> Double, stops: [Double], display: String, id: String,
                            set: @escaping (Double) -> Void) -> some View {
        let lastIndex = Double(max(0, stops.count - 1))
        return VStack(spacing: 4) {
            ZStack {
                sliderTicks
                Slider(value: Binding(get: { Double(MobileCameraExposureStops.nearestIndex(value(), stops: stops)) }, set: { index in
                    guard !stops.isEmpty else { return }
                    let selected = min(max(0, Int(index.rounded())), stops.count - 1)
                    let next = stops[selected]
                    guard next != value() else { return }
                    set(next)
                    controller.noteLiveSettingsInput()
                }), in: 0...max(1, lastIndex), step: 1, onEditingChanged: { editing in
                    if editing { controller.beginLiveSettingsInteraction() }
                    else { controller.endLiveSettingsInteraction() }
                })
                    .tint(.white).frame(minHeight: 44)
                    .disabled(!canAdjust || stops.count < 2)
                    .accessibilityLabel(title).accessibilityValue(display).accessibilityIdentifier(id)
            }
            if let first = stops.first, let last = stops.last {
                sliderLimitRow(stopLimit(first, id: id), stopLimit(last, id: id))
            }
        }
    }

    private func stopLimit(_ value: Double, id: String) -> String {
        switch id {
        case "camera-shutter-slider": shutterText(value)
        case "camera-iso-slider": "\(Int(value.rounded()))"
        case "camera-aperture-slider": apertureText(Float(value))
        default: String(format: "%+.0f", value)
        }
    }

    private func floatBinding(_ keyPath: ReferenceWritableKeyPath<MobileCameraController, Float>) -> Binding<Double> {
        Binding(get: { Double(controller[keyPath: keyPath]) }, set: {
            controller[keyPath: keyPath] = Float($0); applyChanges()
        })
    }

    private func applyChanges() {
        guard pendingCapture == nil, !takingPhoto else { return }
        controller.requestLiveSettings()
    }

    private func takePhoto() {
        guard captureTask == nil, canAdjust, pendingCapture == nil else { return }
        localError = nil; modeNotice = nil; captureNotice = nil; panel = nil
        let request = controller.makeCaptureRequest()
        let saveToPhotos = saveOriginalsToPhotos
        captureTask = Task {
            defer { captureTask = nil; resumeCameraIfNeeded() }
            do {
                let result = try await controller.captureForReview(request: request, saveToPhotos: saveToPhotos)
                let staged = result.capture
                await controller.stopAndWait()
                captureWasConfirmed = false
                reviewAction = nil
                if let warning = controller.lastCaptureWarning { self.captureNotice = warning }
                pendingCapture = staged
                pendingNativePreview = result.nativePreview.flatMap { $0.captureID == staged.id ? $0 : nil }
                if !isVisible {
                    // The camera closed while the shutter was in flight. No
                    // review screen owns this original, so it is deleted now
                    // instead of surviving as an unconfirmed capture.
                    await discardOffscreenCapture(staged)
                }
            } catch is CancellationError {
                // A changed draft, Close or backgrounding invalidates only the
                // pre-shutter wait. Any submitted original still returns durably;
                // a cancelled automatic retry has already deleted its rejected
                // first exposure, so say so instead of failing silently.
                captureNotice = controller.lastCaptureWarning ?? "本次拍摄已取消。"
            } catch {
                localError = error.localizedDescription
                if let warning = controller.lastCaptureWarning { captureNotice = warning }
            }
        }
    }

    private func finishPendingCapture() {
        guard let pendingCapture, reviewAction == nil, captureTask == nil else { return }
        reviewAction = .saving; localError = nil
        captureTask = Task {
            defer { reviewAction = nil; captureTask = nil }
            // Save must not race the 1600 px review decode against the commit's
            // RAW thumbnail decode: stop and await the preview worker first.
            await previewWork.cancelAndWait()
            do {
                let authorized = try await controller.confirmCapture(pendingCapture)
                self.pendingCapture = authorized
                // Only durable authorization forbids Retake. A failed confirm
                // leaves the original awaiting confirmation and retakeable.
                captureWasConfirmed = true
                try await onCapture(authorized)
            } catch { localError = error.localizedDescription }
        }
    }

    private func discardOffscreenCapture(_ capture: MobileStagedCapture) async {
        do { try await controller.discardCapture(capture) }
        catch { print("FilmSim capture: closed-camera original retained: \(error.localizedDescription)") }
        pendingCapture = nil
        pendingNativePreview = nil
    }

    private func retake() {
        guard let pendingCapture, !captureWasConfirmed, reviewAction == nil, captureTask == nil else { return }
        discardAndRetake(pendingCapture)
    }

    private func discardAndRetake(_ pendingCapture: MobileStagedCapture) {
        guard !captureWasConfirmed, reviewAction == nil, captureTask == nil else { return }
        reviewAction = .retaking; localError = nil; captureNotice = nil
        captureTask = Task {
            defer {
                reviewAction = nil; captureTask = nil
                resumeCameraIfNeeded()
            }
            do {
                try await controller.discardCapture(pendingCapture)
                self.pendingCapture = nil; panel = nil
                pendingNativePreview = nil
            } catch { localError = error.localizedDescription }
        }
    }

    private func resumeCameraIfNeeded() {
        guard isVisible, scenePhase == .active, pendingCapture == nil, captureTask == nil, !takingPhoto else { return }
        #if DEBUG && targetEnvironment(simulator)
        if simulationEnabled { return }
        #endif
        Task {
            guard isVisible, scenePhase == .active, pendingCapture == nil, captureTask == nil, !takingPhoto,
                  controller.state != .running, controller.state != .requestingPermission,
                  controller.state != .configuring else { return }
            await controller.start()
        }
    }

    /// The three framing guides share one preference record with the app
    /// settings. A camera-side change is written immediately so reopening the
    /// camera or the app settings shows the same state.
    private func persistGuidePreferences() {
        var preferences = MobileCapturePreferences.load()
        preferences.showsGrid = showsGrid
        preferences.showsLevel = showsLevel
        preferences.showsHistogram = showsHistogram
        preferences.save()
    }

    /// Motion sampling is expensive and pointless while the live camera is not
    /// on screen, in review, or showing a frozen/suspended preview.
    private func updateLevelActivity() {
        let active = showsLevel && isVisible && scenePhase == .active && pendingCapture == nil
            && (controller.state == .running || controller.state == .capturing)
        levelModel.setActive(active)
    }

    private func parameterSummary(_ value: MobileCameraParameter) -> String {
        switch value {
        case .whiteBalance: return controller.whiteBalanceAuto ? "自动" : "\(Int(controller.whiteBalanceTemperature))K"
        case .aperture: return apertureText(controller.exposurePolicy.automaticAperture ? controller.actualAperture : controller.aperture)
        case .shutter: return shutterText(controller.exposurePolicy.automaticShutter ? controller.actualShutterSeconds : controller.shutterSeconds)
        case .iso: return "\(Int(controller.exposurePolicy.automaticISO ? controller.actualISO : controller.iso))"
        case .exposure: return String(format: "%+.1f", controller.exposurePolicy.canAdjustExposureBias ? controller.exposureBias : controller.actualMeteringOffset)
        }
    }

    private var resolutionSummary: String {
        guard let dimensions = controller.selectedPhotoDimensions else { return "— MP" }
        return "\(Int(dimensions.megapixels)) MP"
    }

    private func apertureText(_ value: Float) -> String {
        guard value.isFinite, value > 0 else { return "ƒ/—" }
        var number = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        while number.last == "0" { number.removeLast() }
        if number.last == "." { number.removeLast() }
        return "ƒ/\(number)"
    }

    private func shutterText(_ seconds: Double) -> String {
        MobileCameraExposureLabel.shutter(seconds)
    }
}


private enum MobileCameraPanel: Equatable {
    case parameter(MobileCameraParameter), mode, lens, flash, resolution
    var title: String {
        switch self {
        case .parameter(let value): value == .whiteBalance ? "白平衡" : value.rawValue
        case .mode: "曝光模式"
        case .flash: "闪光灯"
        case .resolution: "格式与尺寸"
        case .lens: "镜头"
        }
    }
}

/// Rasterized glyph silhouettes provide an outline without copying Text into
/// the accessibility tree. Rotate the original and its outline together.
private struct MobileCameraTextOutline: ViewModifier {
    private let offsets: [CGSize] = [
        .init(width: -0.75, height: 0), .init(width: 0.75, height: 0),
        .init(width: 0, height: -0.75), .init(width: 0, height: 0.75),
        .init(width: -0.53, height: -0.53), .init(width: 0.53, height: -0.53),
        .init(width: -0.53, height: 0.53), .init(width: 0.53, height: 0.53)
    ]

    func body(content: Content) -> some View {
        content.background {
            Canvas { context, size in
                if let glyph = context.resolveSymbol(id: 0) {
                    for offset in offsets {
                        context.draw(glyph, at: CGPoint(x: size.width / 2 + offset.width,
                                                       y: size.height / 2 + offset.height))
                    }
                }
            } symbols: {
                content.foregroundStyle(.black).colorMultiply(.black)
                    .accessibilityHidden(true).tag(0)
            }
            .padding(-1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private extension View {
    func cameraTextOutline() -> some View { modifier(MobileCameraTextOutline()) }
}

private struct MobileCameraLayout {
    let size: CGSize
    let safeArea: EdgeInsets
    var nativeLandscape = false
    var portraitAspectRatio: CGFloat = 3 / 4
    var occlusion = EdgeInsets()
    var width: CGFloat { size.width }
    var fullWidth: CGFloat { size.width + safeArea.leading + safeArea.trailing }
    var fullHeight: CGFloat { size.height + safeArea.top + safeArea.bottom }
    /// Chrome avoids active occlusions; the live image stays full-bleed.
    var chromeWidth: CGFloat { max(0, size.width - occlusion.leading - occlusion.trailing) }
    var chromeMidX: CGFloat { occlusion.leading + chromeWidth / 2 }
    var chromeTop: CGFloat { occlusion.top }
    private var bottomInset: CGFloat { safeArea.bottom + occlusion.bottom }
    private var bottomDistance: CGFloat { max(60, bottomInset + 44) }
    var captureY: CGFloat { size.height + bottomInset - bottomDistance }
    var parameterY: CGFloat { max(captureY - 96, preview.maxY + 34) }
    var parameterWidth: CGFloat { min(620, width - (width <= 330 ? 16 : 28)) }
    private var headerBottom: CGFloat { 52 }
    var preview: CGRect {
        if nativeLandscape {
            return MobileCameraLandscapeLayout(portrait: self, rotation: .zero, native: true)
                .preview.offsetBy(dx: 0, dy: -safeArea.top)
        }
        let centerY = fullHeight / 2 - safeArea.top
        // Reserve separate 48-point parameter and 72-point shutter rows, with
        // ten points between each region. Both gravity directions share this
        // exact physical rectangle and the whole window's center.
        let bottom = captureY - 36 - 10 - 48 - 10
        let height = max(120, min(width / portraitAspectRatio, 2 * min(centerY - headerBottom, bottom - centerY)))
        let w = height * portraitAspectRatio
        return CGRect(x: (width - w) / 2, y: centerY - height / 2, width: w, height: height)
    }
    var popoverBottom: CGFloat { parameterY - 24 - 12 }
    var popoverHeight: CGFloat { max(120, popoverBottom - preview.minY) }
}


/// Compact phones rotate a logical canvas inside their portrait-only window.
/// Duo expanded displays and iPad windows already use native landscape axes
/// and keep the chrome upright.
private struct MobileCameraLandscapeLayout {
    let portrait: MobileCameraLayout
    let rotation: Angle
    var native = false
    var width: CGFloat { native ? portrait.width : portrait.fullHeight }
    var height: CGFloat { native ? portrait.fullHeight : portrait.width }
    var safeLeft: CGFloat { native ? portrait.safeArea.leading + portrait.occlusion.leading : (rotation.degrees > 0 ? portrait.safeArea.top : portrait.safeArea.bottom) }
    var safeRight: CGFloat { native ? portrait.safeArea.trailing + portrait.occlusion.trailing : (rotation.degrees > 0 ? portrait.safeArea.bottom : portrait.safeArea.top) }
    var chromeTop: CGFloat { native ? portrait.occlusion.top : 0 }
    var captureInset: CGFloat { max(60, safeRight + 44) }
    var gearRight: CGFloat { height < 375 ? captureInset + 60 : max(26, safeRight + 12) }
    var preview: CGRect {
        // Reuse the measured compact layout's spacing in native landscape axes.
        let source = native
            ? MobileCameraLayout(size: CGSize(width: height, height: width - safeLeft - safeRight),
                                 safeArea: EdgeInsets(top: safeLeft, leading: 0, bottom: safeRight, trailing: 0),
                                 portraitAspectRatio: portrait.portraitAspectRatio)
            : portrait
        return CGRect(x: (width - source.preview.height) / 2, y: (height - source.preview.width) / 2,
                      width: source.preview.height, height: source.preview.width)
    }
    var parameterWidth: CGFloat { preview.width - 24 }
    var parameterX: CGFloat { preview.midX }
    var parameterY: CGFloat { preview.maxY - 33 }
    var popoverBottom: CGFloat { parameterY - 34 }
    var popoverHeight: CGFloat { max(120, popoverBottom - max(72, preview.minY + 12)) }
}
