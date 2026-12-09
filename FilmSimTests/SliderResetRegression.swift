// UIKit production-control gate, from repository root:
// FILMSIM_SIM_SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
// xcrun --sdk iphonesimulator swiftc -D SLIDER_RESET_REGRESSION -parse-as-library \
//   -sdk "$FILMSIM_SIM_SDK" -target arm64-apple-ios17.0-simulator \
//   -module-cache-path /tmp/filmsim-slider-module-cache \
//   -strict-concurrency=complete -warnings-as-errors \
//   'FilmSim/Views/MobileTheme.swift' \
//   'FilmSim/Views/MobileAdjustmentSlider.swift' \
//   'FilmSimTests/SliderResetRegression.swift' \
//   -o /tmp/filmsim-slider-reset-check
// xcrun simctl spawn booted /tmp/filmsim-slider-reset-check
import Foundation
import SwiftUI
import UIKit
#if !SLIDER_RESET_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct SliderResetFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
private enum SliderResetCases {
    private final class Probe {
        var value: Double
        var events: [String] = []
        init(_ value: Double) { self.value = value }
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw SliderResetFailure(description: message) }
    }

    // A standalone Simulator process has no UIApplication event dispatcher.
    // Invoke the control's actual registered selectors, checking its native
    // event wiring without copying the coordinator's interaction logic.
    private static func deliver(_ event: UIControl.Event, to slider: UISlider) {
        for target in slider.allTargets {
            guard let object = target.base as? NSObject else { continue }
            for name in slider.actions(forTarget: object, forControlEvent: event) ?? [] {
                let action = NSSelectorFromString(name)
                if name.contains(":") { object.perform(action, with: slider) }
                else { object.perform(action) }
            }
        }
    }

    static func run() throws {
        let probe = Probe(9000)
        let configuration = MobileSliderControl(title: "色温", value: Binding(
            get: { probe.value }, set: { probe.events.append("value"); probe.value = $0 }),
            range: 2000...12000, defaultValue: 5500, decimals: 0, suffix: " K", displayScale: 1,
            onEditingChanged: { probe.events.append($0 ? "begin" : "end") })
        let coordinator = configuration.makeCoordinator()
        let slider = MobileResettableUISlider(frame: CGRect(x: 0, y: 0, width: 300, height: 28))
        coordinator.connect(slider)
        slider.minimumValue = 2000; slider.maximumValue = 12000; slider.value = 9000
        let knob = slider.thumbRect(forBounds: slider.bounds, trackRect: slider.trackRect(forBounds: slider.bounds), value: slider.value)
        let centre = CGPoint(x: knob.midX, y: knob.midY)
        try require(slider.isPointOnThumb(centre), "Actual thumb was not a reset target")
        guard let doubleTap = slider.gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer })
            .first(where: { $0.numberOfTapsRequired == 2 }) else {
            throw SliderResetFailure(description: "Thumb double-tap recognizer missing")
        }
        let internalPan = UIPanGestureRecognizer()
        slider.addGestureRecognizer(internalPan)
        try require(slider.gestureRecognizerShouldBegin(doubleTap), "UISlider vetoed its admitted thumb reset recognizer")
        try require(slider.gestureRecognizer(doubleTap, shouldRecognizeSimultaneouslyWith: internalPan),
                    "Native slider recognizer prevents thumb double tap")
        let parent = UIView()
        parent.addSubview(slider)
        let scrollingPan = UIPanGestureRecognizer()
        parent.addGestureRecognizer(scrollingPan)
        try require(!slider.gestureRecognizer(doubleTap, shouldRecognizeSimultaneouslyWith: scrollingPan),
                    "Thumb recognizer opted into ancestor scrolling")
        let track = CGPoint(x: 25, y: slider.bounds.midY)
        try require(!slider.isPointOnThumb(track), "Track was treated as the thumb")
        slider.resetForDoubleTap(at: track)
        try require(probe.value == 9000 && probe.events.isEmpty, "Double-tapping the track reset or jumped the value")
        slider.resetForDoubleTap(at: centre)
        try require(probe.value == 5500 && slider.value == 5500, "Thumb reset did not restore explicit default 5500")
        try require(probe.events == ["begin", "value", "end"], "Reset was not one complete edit transaction")

        probe.events = []
        deliver(.touchDown, to: slider)
        slider.setValue(8200, animated: false)
        deliver(.valueChanged, to: slider)
        deliver(.touchUpInside, to: slider)
        try require(probe.value == 8200 && probe.events == ["begin", "value", "end"], "Native drag callbacks or binding stopped working: value=\(probe.value), events=\(probe.events)")
        try require(slider.accessibilityValue == "8200 K", "Accessibility value did not follow dragging")
        try require(slider.accessibilityTraits.contains(.adjustable), "Native adjustable accessibility was removed")

        probe.events = []
        guard let action = slider.accessibilityCustomActions?.first, let handler = action.actionHandler else {
            throw SliderResetFailure(description: "Accessible restore-default action missing")
        }
        try require(handler(action), "Accessible reset was rejected")
        try require(probe.value == 5500 && probe.events == ["begin", "value", "end"], "Accessible reset bypassed the normal edit transaction")

        probe.events = []
        slider.isEnabled = false
        let disabledKnob = slider.thumbRect(forBounds: slider.bounds, trackRect: slider.trackRect(forBounds: slider.bounds), value: slider.value)
        slider.resetForDoubleTap(at: CGPoint(x: disabledKnob.midX, y: disabledKnob.midY))
        try require(probe.events.isEmpty, "Disabled slider accepted a thumb reset")
        try require(!handler(action) && probe.events.isEmpty, "Disabled slider accepted an accessible reset")

        // The camera's EV rail changes the shared control's skin and target:
        // a white system track, the parameter's identifier, signed EV text,
        // an explicit 0 reset and the track tap the SwiftUI slider had.
        let evProbe = Probe(1.5)
        let evConfiguration = MobileSliderControl(title: "曝光补偿", value: Binding(
            get: { evProbe.value }, set: { evProbe.events.append("value"); evProbe.value = $0 }),
            range: -2...2, defaultValue: 0, decimals: 1, suffix: "", displayScale: 1,
            onEditingChanged: { evProbe.events.append($0 ? "begin" : "end") },
            minimumTrackTint: .white,
            maximumTrackTint: UIColor.white.withAlphaComponent(0.1),
            accessibilityIdentifier: "camera-ev-slider",
            accessibilityValueText: { String(format: "%+.1f EV", $0) },
            allowsTrackTap: true)
        let evCoordinator = evConfiguration.makeCoordinator()
        let evSlider = MobileResettableUISlider(frame: CGRect(x: 0, y: 0, width: 300, height: 44))
        evCoordinator.connect(evSlider)
        evConfiguration.update(evSlider, coordinator: evCoordinator, isEnabled: true)
        try require(evSlider.allowsTrackTap, "Camera EV rail did not opt into track taps")
        try require(evSlider.accessibilityIdentifier == "camera-ev-slider", "Camera EV identifier missing")
        try require(evSlider.accessibilityValue == "+1.5 EV",
                    "Camera EV value is not signed: \(evSlider.accessibilityValue ?? "nil")")
        try require(evSlider.minimumTrackTintColor == .white, "Camera EV minimum track is not white")
        let evKnob = evSlider.thumbRect(forBounds: evSlider.bounds,
                                        trackRect: evSlider.trackRect(forBounds: evSlider.bounds),
                                        value: evSlider.value)
        evSlider.resetForDoubleTap(at: CGPoint(x: evKnob.midX, y: evKnob.midY))
        try require(evProbe.value == 0 && evSlider.value == 0, "Camera EV double tap did not restore 0 EV")
        try require(evProbe.events == ["begin", "value", "end"], "Camera EV reset was not one edit transaction")
    }
}

#if SLIDER_RESET_REGRESSION
@main enum SliderResetRegression {
    @MainActor static func main() {
        do {
            try SliderResetCases.run()
            print("Slider reset PASS: thumb-only hit area, explicit default, edit transaction, registered drag callbacks, accessibility and camera EV target")
        } catch {
            print("Slider reset FAIL: \(error)")
            exit(1)
        }
    }
}
#else
@MainActor final class SliderResetRegression: XCTestCase {
    func testThumbOnlyResetAndNativeInteraction() throws { try SliderResetCases.run() }
}
#endif
