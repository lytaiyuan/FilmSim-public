// Foundation-only gate for the production state machine used by the shared
// SwiftUI scene modifier. From the repository root:
// xcrun swiftc -D SCENE_LIFECYCLE_REGRESSION -parse-as-library \
//   -strict-concurrency=complete -warnings-as-errors \
//   -module-cache-path /tmp/filmsim-scene-module-cache \
//   'FilmSim/Model/MobileSceneLifecycle.swift' \
//   'FilmSimTests/MobileSceneLifecycleRegression.swift' \
//   -o /tmp/filmsim-scene-lifecycle-check
// /tmp/filmsim-scene-lifecycle-check
import Foundation
#if !SCENE_LIFECYCLE_REGRESSION
import XCTest
@testable import FilmSim
#endif

private struct SceneLifecycleFailure: Error, CustomStringConvertible {
    let description: String
}

private enum SceneLifecycleCases {
    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw SceneLifecycleFailure(description: message) }
    }

    static func systemPanelsKeepDisplayedAndInflightPreview() throws {
        var state = MobileSceneLifecycle()
        try require(state.phase == .active,"New editor must start active")
        for _ in 0..<3 {
            try require(state.transition(to:.inactive,needsPreview:false).isEmpty,
                        "Inactive system panel flushed, released or restarted the displayed preview")
            try require(state.phase == .inactive,"Inactive phase was not recorded")
            try require(state.transition(to:.inactive,needsPreview:false).isEmpty,
                        "Duplicate inactive event performed work")
            try require(state.transition(to:.active,needsPreview:false).isEmpty,
                        "Closing a system panel restarted an existing/in-flight preview")
        }
        // Missing pixels can be restored when appropriate; merely going
        // inactive never requests rendering or clears the in-flight task.
        try require(state.transition(to:.inactive,needsPreview:true).isEmpty,
                    "Inactive started work while an editor frame was absent")
        try require(state.transition(to:.active,needsPreview:true) == [.restorePreview],
                    "Returning active did not restore a genuinely missing preview")
        try require(state.transition(to:.active,needsPreview:true).isEmpty,
                    "Duplicate active event scheduled a second restore")
    }

    static func backgroundReleasesOnceAndForegroundRestoresOnce() throws {
        var state = MobileSceneLifecycle()
        for _ in 0..<3 {
            try require(state.transition(to:.inactive,needsPreview:false).isEmpty,"Inactive released before background")
            try require(state.transition(to:.background,needsPreview:false) == [.flushEdits,.releasePreview],
                        "Entering background did not flush edits and release exactly once")
            try require(state.phase == .background,"Background phase was not recorded")
            try require(state.transition(to:.background,needsPreview:true).isEmpty,
                        "Duplicate background event released twice")
            try require(state.transition(to:.inactive,needsPreview:true).isEmpty,
                        "Background-to-inactive restored before foreground")
            try require(state.transition(to:.background,needsPreview:true).isEmpty,
                        "Interrupted background cycle released twice")
            try require(state.transition(to:.inactive,needsPreview:true).isEmpty,"Inactive resumed a render")
            try require(state.transition(to:.active,needsPreview:true) == [.restorePreview],
                        "Foreground did not request one missing-preview restore")
            try require(state.transition(to:.active,needsPreview:true).isEmpty,
                        "Duplicate foreground event requested two renders")
        }
    }

    static func directTransitionsAndBusyEditorDoNotRender() throws {
        var state = MobileSceneLifecycle()
        try require(state.transition(to:.active,needsPreview:true).isEmpty,"Initial active notification started unsolicited work")
        try require(state.transition(to:.background,needsPreview:false) == [.flushEdits,.releasePreview],
                    "Direct active-to-background missed cleanup")
        try require(state.transition(to:.active,needsPreview:false).isEmpty,
                    "Foreground rendered while the session was busy or had no selected photo")
        try require(state.transition(to:.active,needsPreview:true).isEmpty,
                    "Duplicate active notification bypassed the session's restore guard")
        try require(state.transition(to:.background,needsPreview:false) == [.flushEdits,.releasePreview],
                    "A new background cycle was not rearmed")
        try require(state.transition(to:.active,needsPreview:true) == [.restorePreview],
                    "Direct background-to-active missed restoration")
    }

    static func run() throws {
        try systemPanelsKeepDisplayedAndInflightPreview()
        try backgroundReleasesOnceAndForegroundRestoresOnce()
        try directTransitionsAndBusyEditorDoNotRender()
    }
}

#if SCENE_LIFECYCLE_REGRESSION
@main enum MobileSceneLifecycleRegression {
    static func main() {
        do {
            try SceneLifecycleCases.run()
            print("Scene lifecycle PASS: system panels keep previews; each background/foreground cycle releases/restores once; duplicate and busy events stay idle")
        } catch {
            print("Scene lifecycle FAIL: \(error)")
            exit(1)
        }
    }
}
#else
final class MobileSceneLifecycleRegression: XCTestCase {
    func testSystemPanelsKeepDisplayedAndInflightPreview() throws { try SceneLifecycleCases.systemPanelsKeepDisplayedAndInflightPreview() }
    func testBackgroundReleasesAndForegroundRestoresOnce() throws { try SceneLifecycleCases.backgroundReleasesOnceAndForegroundRestoresOnce() }
    func testDirectTransitionsAndBusyEditorDoNotRender() throws { try SceneLifecycleCases.directTransitionsAndBusyEditorDoNotRender() }
}
#endif
