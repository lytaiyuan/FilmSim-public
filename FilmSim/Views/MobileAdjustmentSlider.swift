import SwiftUI
import UIKit

@MainActor
struct MobileAdjustmentSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    // Zero keeps existing call sites source compatible. Parameter controls pass
    // their explicit MobileEdit default, including nonzero defaults.
    var defaultValue = 0.0
    var decimals = 0
    var suffix = ""
    var displayScale = 1.0
    var helpText: String? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }
    @State private var showsHelp = false

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11)).foregroundStyle(MobileTheme.text)
                if let helpText {
                    Button { showsHelp = true } label: {
                        Image(systemName: "questionmark.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(MobileTheme.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(title)说明")
                    .accessibilityHint("打开参数说明")
                    .popover(isPresented: $showsHelp) {
                        parameterHelp(helpText)
                    }
                }
                Spacer(minLength: 8)
                Text(String(format: "%.*f", decimals, value*displayScale) + suffix)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(abs(value-defaultValue) > 0.00001 ? MobileTheme.accent : MobileTheme.secondary)
            }
            MobileSliderControl(title: title, value: $value, range: range,
                defaultValue: defaultValue, decimals: decimals, suffix: suffix,
                displayScale: displayScale, onEditingChanged: onEditingChanged)
                .frame(height: 28)
        }
    }

    private func parameterHelp(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(title).font(.headline)
                Spacer(minLength: 0)
                Button { showsHelp = false } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭说明")
            }
            ScrollView {
                Text(text).font(.subheadline).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("adjustment-help-text")
            }
            .frame(idealHeight: 280, maxHeight: 320)
        }
        .padding(16)
        .frame(idealWidth: 312, maxWidth: 312)
        .foregroundStyle(MobileTheme.text)
        .preferredColorScheme(.dark)
        .tint(MobileTheme.accent)
        .presentationBackground(MobileTheme.surface)
        .presentationCompactAdaptation(.popover)
    }
}

@MainActor
struct MobileSliderControl: UIViewRepresentable {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let decimals: Int
    let suffix: String
    let displayScale: Double
    let onEditingChanged: (Bool) -> Void
    /// The camera's EV rail is white on the dark viewfinder; nil keeps the
    /// editor's brass minimum and its line maximum.
    var minimumTrackTint: UIColor? = nil
    var maximumTrackTint: UIColor? = nil
    /// Set by the camera controls so the UI tests can find the native slider.
    var accessibilityIdentifier: String? = nil
    /// The spoken value, when it is not the editor's number + suffix — the
    /// camera reads "+1.5 EV" with the sign the parameter bar shows.
    var accessibilityValueText: ((Double) -> String)? = nil
    /// Whether a touch on the track may move the thumb. The editor's rows
    /// deliberately refuse it (MobileResettableUISlider.beginTracking); the
    /// camera's EV rail keeps the SwiftUI slider's track-tap behavior.
    var allowsTrackTap = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MobileResettableUISlider {
        let slider = MobileResettableUISlider(frame: .zero)
        slider.allowsTrackTap = allowsTrackTap
        context.coordinator.connect(slider)
        update(slider, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
        return slider
    }

    func updateUIView(_ slider: MobileResettableUISlider, context: Context) {
        context.coordinator.parent = self
        update(slider, coordinator: context.coordinator, isEnabled: context.environment.isEnabled)
    }

    /// Shared by makeUIView/updateUIView; internal so the standalone slider
    /// regression can drive the same update path the representable uses.
    func update(_ slider: MobileResettableUISlider, coordinator: Coordinator, isEnabled: Bool) {
        slider.isEnabled = isEnabled
        slider.allowsTrackTap = allowsTrackTap
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.setValue(Float(value), animated: false)
        slider.minimumTrackTintColor = minimumTrackTint ?? UIColor(MobileTheme.accent)
        slider.maximumTrackTintColor = maximumTrackTint ?? UIColor(MobileTheme.line)
        slider.accessibilityLabel = title
        slider.accessibilityIdentifier = accessibilityIdentifier
        coordinator.updateAccessibility(slider)
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: MobileSliderControl
        private var editing = false

        init(_ parent: MobileSliderControl) { self.parent = parent }

        func connect(_ slider: MobileResettableUISlider) {
            slider.trackingDidBegin = { [weak self] in self?.beginEditing() }
            slider.trackingDidEnd = { [weak self] in self?.endEditing() }
            slider.addTarget(self, action: #selector(beginEditing), for: .touchDown)
            slider.addTarget(self, action: #selector(changeValue), for: .valueChanged)
            slider.addTarget(self, action: #selector(endEditing), for: [.touchUpInside, .touchUpOutside, .touchCancel])
            slider.restoreDefault = { [weak self, weak slider] in
                guard let self, let slider else { return }
                self.reset(slider)
            }
        }

        @objc private func beginEditing() {
            guard !editing else { return }
            editing = true
            parent.onEditingChanged(true)
        }

        @objc private func endEditing() {
            guard editing else { return }
            editing = false
            parent.onEditingChanged(false)
        }

        @objc private func changeValue(_ slider: MobileResettableUISlider) {
            let value = min(parent.range.upperBound, max(parent.range.lowerBound, Double(slider.value)))
            parent.value = value
            updateAccessibility(slider)
        }

        private func reset(_ slider: MobileResettableUISlider) {
            // End the native tap's empty tracking transaction first; the reset
            // is one complete edit transaction for history and preview updates.
            endEditing()
            parent.onEditingChanged(true)
            let value = min(parent.range.upperBound, max(parent.range.lowerBound, parent.defaultValue))
            parent.value = value
            slider.setValue(Float(value), animated: false)
            updateAccessibility(slider)
            parent.onEditingChanged(false)
        }

        func updateAccessibility(_ slider: MobileResettableUISlider) {
            let value = Double(slider.value)
            slider.accessibilityValue = parent.accessibilityValueText?(value)
                ?? String(format: "%.*f", parent.decimals, value*parent.displayScale) + parent.suffix
        }
    }
}

/// UIKit retains its normal tracking and adjustable accessibility behavior.
/// Double taps are admitted only on the actual knob; the track and value label
/// are not reset targets. A drag does not wait for a double-tap recognizer.
@MainActor
final class MobileResettableUISlider: UISlider, UIGestureRecognizerDelegate {
    /// The editor's rows start tracking only on the knob, so a stray track tap
    /// cannot jump a parameter. The camera's EV rail opts in to the system
    /// slider's track tap and keeps the double-tap reset thumb-only.
    var allowsTrackTap = false
    var restoreDefault: (() -> Void)?
    var trackingDidBegin: (() -> Void)?
    var trackingDidEnd: (() -> Void)?
    private var resetTap: UITapGestureRecognizer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesBegan = false
        doubleTap.delaysTouchesEnded = false
        doubleTap.delegate = self
        resetTap = doubleTap
        addGestureRecognizer(doubleTap)
        isAccessibilityElement = true
        accessibilityTraits.insert(.adjustable)
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "恢复默认值") { [weak self] _ in
            guard let self, self.isEnabled else { return false }
            self.restoreDefault?()
            return true
        }]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func isPointOnThumb(_ point: CGPoint) -> Bool {
        thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value).contains(point)
    }

    private func trace(_ message: @autoclosure () -> String) {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["FILMSIM_SLIDER_DIAGNOSTICS"] == "1" else { return }
        let line = "\(accessibilityLabel ?? "slider") value=\(value) \(message())\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("filmsim-slider-gestures.log")
        if let file = try? FileHandle(forWritingTo: url) {
            defer { try? file.close() }
            do { try file.seekToEnd(); try file.write(contentsOf: Data(line.utf8)) } catch { }
        } else { try? Data(line.utf8).write(to: url) }
        #endif
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        trace("window=\(window != nil) recognizers=\(gestureRecognizers?.map { String(describing: type(of: $0)) } ?? [])")
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        // Track taps must not move the value before the second tap can be
        // classified. Native thumb dragging and accessibility stay unchanged.
        trace("beginTracking point=\(touch.location(in: self)) thumb=\(thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value))")
        guard allowsTrackTap || isPointOnThumb(touch.location(in: self)) else { return false }
        // Native tracking on newer UIKit can change values without delivering
        // touchDown. Begin history before super can emit the first change.
        trackingDidBegin?()
        let accepted = super.beginTracking(touch, with: event)
        if !accepted { trackingDidEnd?() }
        return accepted
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        trackingDidEnd?()
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        trackingDidEnd?()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        trace("receive reset=\(gestureRecognizer === resetTap) point=\(touch.location(in: self)) thumb=\(thumbRect(forBounds: bounds, trackRect: trackRect(forBounds: bounds), value: value)) accepted=\(isEnabled && isPointOnThumb(touch.location(in: self))) taps=\(touch.tapCount)")
        return isEnabled && isPointOnThumb(touch.location(in: self))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // UISlider vetoes additional gestures beginning on its knob. Our own
        // recognizer already admitted both touches on that knob, and the final
        // reset checks the hit again; only this recognizer bypasses the veto.
        let result = gestureRecognizer === resetTap ? isEnabled : super.gestureRecognizerShouldBegin(gestureRecognizer)
        trace("shouldBegin reset=\(gestureRecognizer === resetTap) state=\(gestureRecognizer.state.rawValue) result=\(result)")
        return result
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === resetTap || otherGestureRecognizer === resetTap else { return false }
        let other = gestureRecognizer === resetTap ? otherGestureRecognizer : gestureRecognizer
        // iOS can implement UISlider tracking with internal recognizers. Let
        // that tracking coexist with our admitted thumb double tap, without
        // opting into simultaneous recognition with an ancestor scroll view.
        let result = other.view === self || other.view?.isDescendant(of: self) == true
        trace("simultaneous other=\(String(describing: type(of: other))) view=\(other.view.map { String(describing: type(of: $0)) } ?? "nil") allow=\(result)")
        return result
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        trace("doubleTapped state=\(recognizer.state.rawValue) point=\(recognizer.location(in: self))")
        guard recognizer.state == .ended else { return }
        resetForDoubleTap(at: recognizer.location(in: self))
    }

    func resetForDoubleTap(at point: CGPoint) {
        trace("resetRequest point=\(point) accepted=\(isEnabled && isPointOnThumb(point)) handler=\(restoreDefault != nil)")
        guard isEnabled, isPointOnThumb(point) else { return }
        restoreDefault?()
    }
}
