import SwiftUI
import MetalKit

struct MetalPhotoCanvas: UIViewRepresentable {
    let session: MobileSession
    var allowsZoom = true
    var resultOnly = false
    var showsImage = true
    var blackBackground = false
    /// Reports the fitted/zoomed scale so the editor can keep paging disabled
    /// while the photo is zoomed in.
    var onViewportScaleChange: ((CGFloat) -> Void)? = nil
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Coordinator { Coordinator(device: session.renderer.device) }
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: session.renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0.035, 0.037, 0.038, 1)
        view.framebufferOnly = true
        view.enableSetNeedsDisplay = true; view.isPaused = true
        view.autoResizeDrawable = true
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.delegate = context.coordinator
        view.isAccessibilityElement = true
        view.accessibilityLabel = "照片编辑预览"
        view.accessibilityIdentifier = "preview-canvas"
        view.accessibilityTraits = .image
        context.coordinator.installGestures(on: view)
        context.coordinator.onScaleChange = onViewportScaleChange
        return view
    }
    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator.onScaleChange = onViewportScaleChange
        view.clearColor = blackBackground ? MTLClearColorMake(0, 0, 0, 1) : MTLClearColorMake(0.035, 0.037, 0.038, 1)
        // Keep the developed texture on screen until the original is ready.
        let comparing = session.isShowingOriginal && !resultOnly
        context.coordinator.update(view: view,
            texture: showsImage ? (comparing ? session.preview?.original : session.preview?.texture) : nil,
            selection: session.selection, comparing: comparing,
            allowsZoom: allowsZoom, isActive: scenePhase == .active)
        switch scenePhase {
        case .active:
            // Re-present the retained texture after a system overlay. Display
            // gestures and foreground redraws never invoke the photo engine.
            view.setNeedsDisplay()
        case .background:
            view.releaseDrawables()
        case .inactive:
            break
        @unknown default:
            break
        }
    }
    static func dismantleUIView(_ view: MTKView, coordinator: Coordinator) {
        view.delegate = nil
        coordinator.detach()
        view.releaseDrawables()
    }

    final class Coordinator: NSObject, MTKViewDelegate, UIGestureRecognizerDelegate {
        private var texture: MTLTexture?
        private var imageSize = CGSize.zero
        private var selection: UUID?
        private var viewport = MobilePreviewViewport()
        private var viewportBeforeCompare: MobilePreviewViewport?
        private var comparing = false
        private var allowsZoom = true
        private var isActive = false
        private weak var view: MTKView?
        private var pinch: UIPinchGestureRecognizer?
        private var pan: UIPanGestureRecognizer?
        private var doubleTap: UITapGestureRecognizer?
        /// Moves to the neighbouring photo by ±1. Installed by the canvas so the
        /// gesture layer never needs to know how the library is ordered.
        private var lastPinchLocation: CGPoint?
        #if DEBUG
        private let diagnosticID = UUID().uuidString
        #endif
        var onScaleChange: ((CGFloat) -> Void)?
        private var lastReportedScale: CGFloat = 1
        private let queue: MTLCommandQueue?
        private let pipeline: MTLRenderPipelineState?

        init(device: MTLDevice?) {
            queue = device?.makeCommandQueue()
            let descriptor = MTLRenderPipelineDescriptor()
            let library = device?.makeDefaultLibrary()
            descriptor.vertexFunction = library?.makeFunction(name: "mobileCanvasVertex")
            descriptor.fragmentFunction = library?.makeFunction(name: "mobileCanvasFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try? device?.makeRenderPipelineState(descriptor: descriptor)
        }

        func installGestures(on view: MTKView) {
            self.view = view
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
            pan.maximumNumberOfTouches = 1
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            for gesture in [pinch, pan, doubleTap] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
            self.pinch = pinch; self.pan = pan; self.doubleTap = doubleTap
            view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "恢复适合屏幕",
                target: self, selector: #selector(resetForAccessibility(_:)))]
        }

        func update(view: MTKView, texture: MTLTexture?, selection: UUID?, comparing: Bool,
                    allowsZoom: Bool, isActive: Bool) {
            if self.selection != selection {
                self.selection = selection
                imageSize = .zero
                viewport.reset()
                viewportBeforeCompare = nil
                cancelActiveGestures()
            }
            if comparing, !self.comparing {
                viewportBeforeCompare = viewport
                viewport.reset()
            } else if !comparing, let saved = viewportBeforeCompare {
                viewport = saved
                viewportBeforeCompare = nil
            }
            self.texture = texture
            if let texture { imageSize = CGSize(width: texture.width, height: texture.height) }
            self.comparing = comparing
            self.isActive = isActive
            self.allowsZoom = allowsZoom
            if !allowsZoom { viewport.reset() }
            let enabled = allowsZoom && isActive
            for gesture in [pinch, pan, doubleTap] {
                if gesture?.isEnabled != enabled { gesture?.isEnabled = enabled }
            }
            if !isActive { lastPinchLocation = nil }
            viewport.constrain(imageSize: imageSize, viewportSize: view.bounds.size)
            updateAccessibility(view)
            reportScale()
        }

        func detach() {
            isActive = false
            texture = nil
            for gesture in [pinch, pan, doubleTap] {
                if let gesture { view?.removeGestureRecognizer(gesture) }
            }
            view?.accessibilityCustomActions = nil
            view = nil
        }

        private func cancelActiveGestures() {
            for gesture in [pinch, pan, doubleTap] {
                gesture?.isEnabled = false
            }
            lastPinchLocation = nil
        }

        @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
            guard allowsZoom, isActive, let view, texture != nil else { return }
            let location = gesture.location(in: view)
            switch gesture.state {
            case .began:
                lastPinchLocation = location
                gesture.scale = 1
            case .changed:
                let previous = lastPinchLocation ?? location
                viewport.setScale(viewport.scale*gesture.scale, anchor: previous,
                                  imageSize: imageSize, viewportSize: view.bounds.size)
                viewport.pan(by: CGPoint(x: location.x-previous.x, y: location.y-previous.y),
                             imageSize: imageSize, viewportSize: view.bounds.size)
                lastPinchLocation = location
                gesture.scale = 1
                redraw()
                reportScale()
            case .ended, .cancelled, .failed:
                lastPinchLocation = nil
                reportScale()
            default:
                break
            }
        }

        @objc private func panned(_ gesture: UIPanGestureRecognizer) {
            guard allowsZoom, isActive, let view, texture != nil else { return }
            if gesture.state == .began || gesture.state == .changed {
                viewport.pan(by: gesture.translation(in: view), imageSize: imageSize,
                             viewportSize: view.bounds.size)
                gesture.setTranslation(.zero, in: view)
                redraw()
            }
        }

        @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, allowsZoom, isActive, let view, texture != nil else { return }
            if viewport.scale > 1.01 { viewport.reset() }
            else {
                viewport.setScale(2.5, anchor: gesture.location(in: view),
                                  imageSize: imageSize, viewportSize: view.bounds.size)
            }
            redraw()
            reportScale()
        }

        @objc private func resetForAccessibility(_ action: UIAccessibilityCustomAction) -> Bool {
            guard view != nil else { return false }
            viewport.reset()
            redraw()
            reportScale()
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            // Swiping stays available when the open photo has no texture (a
            // failed or slow decode), so a broken frame can be left by swiping.
            guard allowsZoom, isActive, texture != nil else { return false }
            return gestureRecognizer !== pan || viewport.scale > 1.001
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer === pinch && otherGestureRecognizer === pan) ||
                (gestureRecognizer === pan && otherGestureRecognizer === pinch)
        }

        private func redraw() {
            guard let view else { return }
            viewport.constrain(imageSize: imageSize, viewportSize: view.bounds.size)
            updateAccessibility(view)
            if isActive { view.setNeedsDisplay() }
        }

        private func reportScale() {
            guard abs(viewport.scale - lastReportedScale) > 0.001 else { return }
            lastReportedScale = viewport.scale
            onScaleChange?(viewport.scale)
        }

        private func updateAccessibility(_ view: MTKView) {
            let label = comparing ? "原片" : "编辑结果"
            var value = String(format: "%@，缩放 %.2f 倍，水平偏移 %.0f，垂直偏移 %.0f",
                               label, Double(viewport.scale), Double(viewport.offset.x), Double(viewport.offset.y))
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--filmsim-editor-experiment") ||
                ProcessInfo.processInfo.environment["FILMSIM_PREVIEW_VIEWPORT_DIAGNOSTICS"] == "1" {
                let limits = viewport.limits(imageSize: imageSize, viewportSize: view.bounds.size)
                let state: [String: Any] = ["scale": Double(viewport.scale),
                    "offsetX": Double(viewport.offset.x), "offsetY": Double(viewport.offset.y),
                    "limitX": Double(limits.x), "limitY": Double(limits.y),
                    "imageWidth": Double(imageSize.width), "imageHeight": Double(imageSize.height),
                    "viewportWidth": Double(view.bounds.width), "viewportHeight": Double(view.bounds.height),
                    "coordinatorID": diagnosticID]
                if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]),
                   let json = String(data: data, encoding: .utf8) { value += " " + json }
            }
            #endif
            view.accessibilityValue = value
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { redraw() }
        func draw(in view: MTKView) {
            // A previously scheduled display can arrive during deactivation.
            guard isActive, view.bounds.width > 0, view.bounds.height > 0,
                  view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
            viewport.constrain(imageSize: imageSize, viewportSize: view.bounds.size)
            updateAccessibility(view)
            guard let command = queue?.makeCommandBuffer(), let pass = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable, let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
            if let texture, let pipeline {
                    let fitted = MobilePreviewViewport.fittedSize(imageSize: imageSize, viewportSize: view.bounds.size)
                let width = fitted.width*viewport.scale
                let height = fitted.height*viewport.scale
                // Keep the Metal viewport within the drawable even at 8x on
                // a large Retina screen. Clip a transformed image quad instead.
                var transform = SIMD4<Float>(Float(width/view.bounds.width),
                    Float(height/view.bounds.height),
                    Float(2*viewport.offset.x/view.bounds.width),
                    Float(-2*viewport.offset.y/view.bounds.height))
                encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                    width: Double(view.drawableSize.width), height: Double(view.drawableSize.height),
                    znear: 0, zfar: 1))
                encoder.setVertexBytes(&transform, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentTexture(texture, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            encoder.endEncoding(); command.present(drawable); command.commit()
        }
    }
}
