// Site capture UI tests for the FilmSim website manual.
// Runs real XCUITest gestures against the production Debug app installed on a
// Simulator, then saves full-device screenshots as attachments. This file is
// inert outside the temporary runner project (FILMSIM_SITE_CAPTURE_TESTS).
#if FILMSIM_SITE_CAPTURE_TESTS
import XCTest
import UIKit

final class FilmSimSiteCaptureUITests: XCTestCase {
    private var bundleIdentifier: String {
        ProcessInfo.processInfo.environment["FILMSIM_SITE_BUNDLE_ID"] ?? "com.liyang.FilmSim"
    }
    private var primaryPhotoID: String {
        ProcessInfo.processInfo.environment["FILMSIM_SITE_PHOTO_ID"] ?? ""
    }
    private var cameraExperimentName: String {
        ProcessInfo.processInfo.environment["FILMSIM_SITE_CAMERA_EXPERIMENT"] ?? "FilmSimCameraControlsExperiment-" + UUID().uuidString
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Helpers

    @MainActor
    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = arguments
        app.launch()
        return app
    }

    @MainActor
    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    @discardableResult
    private func waitFor(_ element: XCUIElement, _ timeout: TimeInterval = 30, _ message: String = "") -> Bool {
        let result = element.waitForExistence(timeout: timeout)
        XCTAssertTrue(result, message.isEmpty ? "missing element: \(element)" : message)
        return result
    }

    @MainActor
    private func anyElement(_ app: XCUIApplication, identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func tap(_ app: XCUIApplication, _ label: String, timeout: TimeInterval = 20) {
        let button = app.buttons[label]
        if button.waitForExistence(timeout: timeout) { button.tap(); return }
        let any = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(any.waitForExistence(timeout: 5), "cannot tap \(label)")
        any.tap()
    }

    @MainActor
    private func tapIdentifier(_ app: XCUIApplication, _ identifier: String, timeout: TimeInterval = 20) {
        let element = anyElement(app, identifier: identifier)
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "cannot tap \(identifier)")
        element.tap()
    }

    /// Taps a row that may live below the fold of a scrolling list.
    @MainActor
    private func tapListRow(_ app: XCUIApplication, _ identifier: String, listIdentifier: String, timeout: TimeInterval = 25) {
        let element = anyElement(app, identifier: identifier)
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "row \(identifier) never appeared")
        if element.isHittable { element.tap(); return }
        let list = anyElement(app, identifier: listIdentifier)
        for _ in 0 ..< 8 {
            if element.isHittable { element.tap(); return }
            if list.exists { list.swipeUp() } else { app.swipeUp() }
            Thread.sleep(forTimeInterval: 0.35)
        }
        if !element.isHittable { app.swipeUp() }
        element.tap()
    }

    /// Switches the editor stage. Frame-enabled photos open on the finishing
    /// stage with the crop/frame tool, so every development-tool test selects
    /// 显影前 explicitly first.
    @MainActor
    private func selectStage(_ app: XCUIApplication, _ label: String) {
        let button = app.buttons[label]
        if button.waitForExistence(timeout: 20) {
            button.tap()
            Thread.sleep(forTimeInterval: 1.0)
        }
    }

    /// Waits for the production library grid, and steps through the index
    /// rebuild alert when the seeded originals have no index yet.
    @MainActor
    private func reachLibrary(_ app: XCUIApplication) {
        let rebuild = app.buttons["重建照片库索引"]
        if rebuild.waitForExistence(timeout: 12) {
            rebuild.tap()
        }
        let cell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-")).firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 120), "library grid never appeared")
        // Thumbnails develop asynchronously; give the grid a beat before shots.
        Thread.sleep(forTimeInterval: 4)
    }

    @MainActor
    private func openEditor(_ app: XCUIApplication, photoID: String? = nil) {
        reachLibrary(app)
        let id = photoID ?? primaryPhotoID
        var cell: XCUIElement
        if !id.isEmpty {
            cell = anyElement(app, identifier: "library-photo-" + id)
            if !cell.waitForExistence(timeout: 6) {
                cell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-")).firstMatch
            }
        } else {
            cell = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-")).firstMatch
        }
        XCTAssertTrue(cell.waitForExistence(timeout: 20), "no library cell")
        cell.tap()
        waitFor(app.buttons["显影前"], 60, "editor never opened")
        // The first development after a cold launch takes a moment.
        Thread.sleep(forTimeInterval: 5)
    }

    @MainActor
    private func scrollEditorPanelDown(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
        Thread.sleep(forTimeInterval: 0.6)
    }

    // MARK: - 0. Library preparation (index rebuild)

    @MainActor
    func testPrepareLibrary() throws {
        let app = launch()
        reachLibrary(app)
        capture("library-prepared")
        app.terminate()
    }

    // MARK: - 1. Library + import sheet

    @MainActor
    func testCaptureLibrary() throws {
        let app = launch()
        reachLibrary(app)
        capture("library")
        tapIdentifier(app, "library-add-photo")
        let photosOption = app.buttons["照片图库"]
        XCTAssertTrue(photosOption.waitForExistence(timeout: 25), "import sheet missing")
        Thread.sleep(forTimeInterval: 1.2)
        capture("import-sheet")
        app.terminate()
    }

    // MARK: - 2. Multi-selection

    @MainActor
    func testCaptureSelection() throws {
        let app = launch()
        reachLibrary(app)
        let cells = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-"))
        XCTAssertGreaterThan(cells.count, 1, "need at least two photos")
        cells.element(boundBy: 0).press(forDuration: 1.1)
        Thread.sleep(forTimeInterval: 1.0)
        let choose = app.buttons["选择照片"]
        if choose.waitForExistence(timeout: 6) {
            choose.tap()
        } else {
            // Some iOS versions show the context menu with a different order;
            // fall back to the long-press menu item by label search.
            let menuItem = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "选择照片")).firstMatch
            if menuItem.waitForExistence(timeout: 4) { menuItem.tap() }
        }
        Thread.sleep(forTimeInterval: 0.8)
        let refreshed = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-"))
        if refreshed.count > 2 {
            refreshed.element(boundBy: 1).tap()
            refreshed.element(boundBy: 2).tap()
        }
        Thread.sleep(forTimeInterval: 1.2)
        capture("library-select")
        app.terminate()
    }

    // MARK: - 3. Editor overview

    @MainActor
    func testCaptureEditor() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        Thread.sleep(forTimeInterval: 2.0)
        capture("editor-front")
        selectStage(app, "显影后")
        Thread.sleep(forTimeInterval: 5)
        capture("editor-back")
        tapIdentifier(app, "editor-more-options")
        Thread.sleep(forTimeInterval: 1.2)
        capture("more-menu")
        app.terminate()
    }

    // MARK: - 4. Film library

    @MainActor
    func testCaptureFilmLibrary() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        tap(app, "胶片")
        Thread.sleep(forTimeInterval: 1.5)
        capture("film-panel")
        tapIdentifier(app, "film-library-open")
        waitFor(anyElement(app, identifier: "film-library-list"), 25, "film library list missing")
        Thread.sleep(forTimeInterval: 2.0)
        capture("film-library")
        tapListRow(app, "film-library-kodak_tri_x_400", listIdentifier: "film-library-list")
        waitFor(anyElement(app, identifier: "film-library-detail-title"), 20, "film detail missing")
        Thread.sleep(forTimeInterval: 1.5)
        capture("film-detail")
        tapIdentifier(app, "film-library-apply")
        Thread.sleep(forTimeInterval: 2.0)
        if anyElement(app, identifier: "film-library-close").exists {
            tapIdentifier(app, "film-library-close")
        }
        Thread.sleep(forTimeInterval: 8)
        capture("film-applied")
        app.terminate()
    }

    // MARK: - 5. Input / print panels

    @MainActor
    func testCaptureInputPrint() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        tap(app, "输入")
        Thread.sleep(forTimeInterval: 2.0)
        capture("input-panel")
        scrollEditorPanelDown(app)
        capture("input-panel-scroll")
        tap(app, "印相")
        Thread.sleep(forTimeInterval: 2.0)
        capture("print-panel")
        scrollEditorPanelDown(app)
        capture("print-panel-scroll")
        app.terminate()
    }

    // MARK: - 6. Edge + date back

    @MainActor
    func testCaptureEdgeDate() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        tap(app, "片边")
        Thread.sleep(forTimeInterval: 2.0)
        capture("edge-panel-off")
        // The panel's master switch is the first switch on the page.
        let toggle = app.switches.firstMatch
        if toggle.waitForExistence(timeout: 6) {
            toggle.tap()
            Thread.sleep(forTimeInterval: 6)
            capture("edge-panel")
        } else {
            capture("edge-panel")
        }
        tap(app, "日期后背")
        Thread.sleep(forTimeInterval: 2.5)
        capture("date-panel")
        app.terminate()
    }

    // MARK: - 7. Finishing panels + picture frames

    @MainActor
    func testCaptureFinishing() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影后")
        Thread.sleep(forTimeInterval: 3)
        tap(app, "光线")
        Thread.sleep(forTimeInterval: 1.8)
        capture("light-panel")
        tap(app, "色彩")
        Thread.sleep(forTimeInterval: 1.8)
        capture("color-panel")
        tap(app, "曲线")
        Thread.sleep(forTimeInterval: 1.8)
        capture("curves-panel")
        tap(app, "裁剪与画框")
        Thread.sleep(forTimeInterval: 2.0)
        capture("crop-panel")
        if !anyElement(app, identifier: "frame-library-open").waitForExistence(timeout: 4) {
            tap(app, "画框")
            Thread.sleep(forTimeInterval: 1.2)
        }
        tapIdentifier(app, "frame-library-open")
        waitFor(anyElement(app, identifier: "frame-library-list"), 25, "frame library missing")
        Thread.sleep(forTimeInterval: 2.5)
        capture("frame-library")
        tapListRow(app, "frame-library-signedEdition", listIdentifier: "frame-library-list")
        waitFor(anyElement(app, identifier: "frame-library-full-preview"), 25, "frame preview missing")
        Thread.sleep(forTimeInterval: 2.0)
        capture("frame-detail")
        tapIdentifier(app, "frame-library-apply")
        Thread.sleep(forTimeInterval: 2.0)
        if anyElement(app, identifier: "frame-library-close").exists {
            tapIdentifier(app, "frame-library-close")
        }
        Thread.sleep(forTimeInterval: 10)
        capture("framed-editor")
        app.terminate()
    }

    // MARK: - 8. Crop editor

    @MainActor
    func testCaptureCropEditor() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影后")
        Thread.sleep(forTimeInterval: 3)
        tap(app, "裁剪与画框")
        Thread.sleep(forTimeInterval: 2.0)
        if !anyElement(app, identifier: "crop-open-editor").waitForExistence(timeout: 4) {
            tap(app, "裁剪")
            Thread.sleep(forTimeInterval: 1.2)
        }
        tapIdentifier(app, "crop-open-editor")
        waitFor(app.buttons["完成"], 40, "crop editor never opened")
        Thread.sleep(forTimeInterval: 4)
        capture("crop-editor")
        let cancel = app.buttons["取消"]
        if cancel.exists { cancel.tap() }
        app.terminate()
    }

    // MARK: - 9. Export

    @MainActor
    func testCaptureExport() throws {
        let app = launch()
        openEditor(app)
        tap(app, "导出当前照片")
        waitFor(app.buttons["导出 1 张照片"], 20, "export sheet missing")
        Thread.sleep(forTimeInterval: 2.0)
        capture("export-sheet")
        let start = app.buttons["导出 1 张照片"]
        XCTAssertTrue(start.waitForExistence(timeout: 10), "export primary button missing")
        if start.isEnabled { start.tap() }
        let page = anyElement(app, identifier: "export-page")
        XCTAssertTrue(page.waitForExistence(timeout: 30), "export page never appeared")
        Thread.sleep(forTimeInterval: 2.5)
        capture("export-progress")
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 180), "export never finished")
        Thread.sleep(forTimeInterval: 1.0)
        capture("export-done")
        done.tap()
        app.terminate()
    }

    // MARK: - 10. Original export sheet entry from the editor menu

    @MainActor
    func testCaptureExportOriginal() throws {
        let app = launch()
        openEditor(app)
        tapIdentifier(app, "editor-more-options")
        Thread.sleep(forTimeInterval: 1.2)
        let export = app.buttons["导出未修改的原片"]
        if export.waitForExistence(timeout: 4) {
            export.tap()
        } else {
            app.tap()
            tap(app, "导出当前照片")
            let original = anyElement(app, identifier: "export-original")
            XCTAssertTrue(original.waitForExistence(timeout: 12), "original export entry missing")
            original.tap()
        }
        Thread.sleep(forTimeInterval: 2.5)
        capture("export-original")
        app.terminate()
    }

    // MARK: - 11. Settings / about

    @MainActor
    func testCaptureSettings() throws {
        let app = launch()
        reachLibrary(app)
        tapIdentifier(app, "library-settings")
        Thread.sleep(forTimeInterval: 2.5)
        capture("settings")
        app.terminate()
    }

    /// A normal launch has no skip argument. The splash must not remain over
    /// the library and swallow the first tap, which would break every existing
    /// UI test that taps as soon as the header exists.
    @MainActor
    func testSplashDoesNotCoverNormalLaunch() throws {
        let app = launch()
        let settings = app.buttons["library-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 6),
                      "settings did not open: the splash overlay swallowed the first tap")
        app.terminate()
    }

    /// Settings support links and the paper contact card. The card uses the
    /// redesigned QR (Tools/build-wechat-qr.py), so this is also the visual
    /// acceptance shot for the new contact sheet.
    @MainActor
    func testCaptureContact() throws {
        let app = launch(["--filmsim-skip-splash"])
        reachLibrary(app)
        tapIdentifier(app, "library-settings")
        Thread.sleep(forTimeInterval: 1.5)
        let contact = anyElement(app, identifier: "settings-contact")
        for _ in 0 ..< 4 where !contact.isHittable {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.45)
        }
        XCTAssertTrue(contact.isHittable, "settings contact row never became tappable")
        contact.tap()
        Thread.sleep(forTimeInterval: 1.5)
        capture("contact")
        let copy = anyElement(app, identifier: "contact-email-copy")
        if copy.waitForExistence(timeout: 5) {
            copy.tap()
            Thread.sleep(forTimeInterval: 0.5)
            capture("contact-copied")
        }
        app.terminate()
    }

    // MARK: - 12. Camera page (Simulator has no camera hardware)

    @MainActor
    func testCaptureCamera() throws {
        let app = launch()
        reachLibrary(app)
        tapIdentifier(app, "library-camera")
        Thread.sleep(forTimeInterval: 6)
        for label in ["允许", "好", "知道了"] where app.buttons[label].exists {
            app.buttons[label].tap()
            Thread.sleep(forTimeInterval: 1.0)
        }
        Thread.sleep(forTimeInterval: 2.0)
        capture("camera")
        app.terminate()
    }


    // MARK: - 15. Website showcase screenshots (unframed library)

    @MainActor
    func testCaptureShowcasePanels() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        tap(app, "胶片")
        Thread.sleep(forTimeInterval: 2.2)
        capture("showcase-film")
        tap(app, "印相")
        Thread.sleep(forTimeInterval: 2.2)
        capture("showcase-print")
        selectStage(app, "显影后")
        Thread.sleep(forTimeInterval: 2.2)
        tap(app, "裁剪与画框")
        Thread.sleep(forTimeInterval: 2.2)
        if !anyElement(app, identifier: "frame-library-open").waitForExistence(timeout: 4) {
            tap(app, "画框")
            Thread.sleep(forTimeInterval: 1.4)
        }
        capture("showcase-frame")
        tapIdentifier(app, "frame-library-open")
        Thread.sleep(forTimeInterval: 2.5)
        capture("showcase-frame-library")
        app.terminate()
    }


    // MARK: - 16. Frame canvases from the real device library

    @MainActor
    func testCaptureFrameCanvases() throws {
        let photos: [(String, String)] = [
        ("8497B3D7-23EC-4C8A-9639-35A3902ADB95", "DSC03536"),
        ("AA123B8E-395B-42CB-B423-F5686DF0E17D", "DSC03513"),
        ("9476C918-4235-4039-AB7F-59630F11B602", "DSC02099-2"),
        ("6C47865F-1DD8-4EDF-8179-C4C3F8A12C05", "DSC02103-2"),
        ("33D6DBCE-A4A1-4C16-AB45-801E5517C660", "DSC00842"),
        ("CF671972-E74A-4674-B79C-3A14FB84CD28", "DSC00544"),
        ("28640D31-5E4F-4BCF-9727-DC54EE70D942", "DSC01970"),
        ("484AC03C-19CF-4FD0-8EF4-AE34C597B348", "DSC00158"),
        ("C668D126-6E81-4BBB-9CD6-22FA439A1F80", "DSC00151"),
        ("D0A5E820-8C64-4B04-9C3C-9C5EEA472B20", "DSC06849"),
        ("97BDF02E-C385-4362-8C26-774A4FD84375", "DSC04731"),
        ("DA6C7E43-178B-4369-A8E5-23E80D93D101", "DSC06448"),
        ("66690A10-1174-401E-B7A7-BD061496E21B", "DSC06225"),
        ("C72066C9-003A-4224-AB57-76117BB965DE", "DSC06212"),
        ("85CCAD5D-5F32-4BCF-B3BD-542F57F47258", "DSC06205"),
        ("D094F121-95CF-49B7-9318-DB295F46DE84", "DSC06125"),
        ("25E56E0D-7907-4928-93E6-806B5BF0571F", "DSC00511"),
        ("80466083-AA1E-4DAF-AC87-571117041C08", "DSC08098"),
        ("35420B9F-CC4C-4961-9B2A-AA8075B4FFBE", "DSC08096"),
        ("5395D9BA-4026-4E3D-8030-FD15DC00633D", "DSC07463")
        ]
        for (id, name) in photos {
            let app = launch()
            openEditor(app, photoID: id)
            Thread.sleep(forTimeInterval: 7)
            capture("frame-canvas-" + name)
            app.terminate()
            Thread.sleep(forTimeInterval: 0.4)
        }
    }


    // MARK: - 17. Export progress page from the real device library

    @MainActor
    func testCaptureExportPage() throws {
        let app = launch()
        openEditor(app)
        let exportButton = app.buttons["editor-export"]
        if exportButton.waitForExistence(timeout: 6) && exportButton.isHittable {
            exportButton.tap()
        } else {
            let labelled = app.buttons["导出当前照片"]
            if labelled.waitForExistence(timeout: 4) { labelled.tap() }
        }
        Thread.sleep(forTimeInterval: 5)
        capture("export-page")
        app.terminate()
    }


    // MARK: - 18. Film-stock comparison canvas (RAW develop preview)

    @MainActor
    func testCaptureFilmCanvas() throws {
        let app = launch()
        openEditor(app, photoID: "25E56E0D-7907-4928-93E6-806B5BF0571F")
        Thread.sleep(forTimeInterval: 6)
        capture("film-canvas")
        app.terminate()
    }

    // MARK: - 13. Hold the Duo open-screen states for an external capture
    // XCUIScreen on the foldable returns the outer LCD (black while open), so
    // the Duo open-screen shots are grabbed by a parallel `simctl io` watcher.

    @MainActor
    func testHoldDuoCapture() throws {
        let app = launch()
        openEditor(app)
        selectStage(app, "显影前")
        Thread.sleep(forTimeInterval: 30)
        selectStage(app, "显影后")
        Thread.sleep(forTimeInterval: 30)
        app.terminate()
    }

    // MARK: - 14. Camera interface with the Simulator control harness

    @MainActor
    func testCaptureCameraControls() throws {
        let app = launch(["--filmsim-camera-controls-experiment", cameraExperimentName, "--filmsim-camera-fixture"])
        waitFor(anyElement(app, identifier: "camera-capture"), 40, "camera controls never appeared")
        Thread.sleep(forTimeInterval: 5)
        capture("camera-ui")
        if app.buttons["camera-mode-picker"].exists {
            app.buttons["camera-mode-picker"].tap()
            Thread.sleep(forTimeInterval: 1.5)
            capture("camera-mode-menu")
        }
        app.terminate()
    }
}
#endif