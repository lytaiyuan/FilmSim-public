// Real XCUITest gestures against the installed Debug FilmSim editor experiment.
// Run Tools/check-editor-ui.py --udid <simulator> --fixture-name
// FilmSimExportExperiment-<name> [--fixture /absolute/path/to/test-image.png].
// The runner is a temporary UI-test-only project; this file is inert in regular
// app/unit-test builds. No selector dispatch substitutes for the gestures here.
#if FILMSIM_EDITOR_UI_TESTS
import XCTest
import UIKit

final class FilmSimEditorGestureUITests: XCTestCase {
    private var experimentName: String {
        ProcessInfo.processInfo.environment["FILMSIM_EDITOR_FIXTURE_NAME"] ?? "FilmSimExportExperiment-ui-gestures"
    }
    private var quarterTurnFixtureName: String {
        ProcessInfo.processInfo.environment["FILMSIM_EDITOR_QUARTER_TURN_FIXTURE_NAME"] ?? experimentName+"-quarter-turn-3x2"
    }
    private var bundleIdentifier: String {
        ProcessInfo.processInfo.environment["FILMSIM_EDITOR_BUNDLE_ID"] ?? "com.liyang.FilmSim"
    }

    @MainActor
    private func configureMetalValidation(_ app: XCUIApplication) {
        if ProcessInfo.processInfo.environment["FILMSIM_METAL_VALIDATION"] == "1" {
            app.launchEnvironment["MTL_DEBUG_LAYER"] = "1"
            app.launchEnvironment["METAL_DEVICE_WRAPPER_TYPE"] = "1"
        }
    }

    @MainActor
    private func editor(fixtureName: String? = nil, filmEdge: Bool = false,
                        postCropRegression: Bool = false,
                        sceneLifecycleRegression: Bool = false,
                        previewToolsRegression: Bool = false,
                        standardTextRegression: Bool = false,
                        compareSnapshotRegression: Bool = false) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-editor-experiment", fixtureName ?? experimentName]
        if filmEdge { app.launchArguments.append("--film-edge") }
        if postCropRegression { app.launchArguments.append("--post-crop-regression") }
        if sceneLifecycleRegression { app.launchArguments.append("--scene-lifecycle-regression") }
        if previewToolsRegression { app.launchArguments.append("--preview-tools-regression") }
        if standardTextRegression { app.launchArguments.append("--standard-text-regression") }
        if compareSnapshotRegression { app.launchArguments.append("--compare-snapshot-regression") }
        app.launchEnvironment["FILMSIM_SLIDER_DIAGNOSTICS"] = "1"
        configureMetalValidation(app)
        app.launch()
        return app
    }

    @MainActor
    private func numbers(_ value: Any?) -> [Double] {
        let text = String(describing: value ?? "")
        let expression = try! NSRegularExpression(pattern: "[-+]?(?:[0-9]*[.])?[0-9]+")
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).flatMap { Double(text[$0]) }
        }
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        print("FILMSIM_UI_TREE \(name)\n\(app.debugDescription)")
    }

    @MainActor
    private func wait(_ element: XCUIElement, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "Missing \(element)", file: file, line: line)
    }

    @MainActor
    private func thumb(_ slider: XCUIElement, value: Double, range: ClosedRange<Double>) -> XCUICoordinate {
        let fraction = min(1, max(0, (value-range.lowerBound)/(range.upperBound-range.lowerBound)))
        let x = 15 + max(1, slider.frame.width-30)*fraction
        return slider.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: slider.frame.height/2))
    }

    @MainActor
    private func drag(_ slider: XCUIElement, from value: Double, to next: Double, range: ClosedRange<Double>) {
        thumb(slider, value: value, range: range).press(forDuration: 0.08,
            thenDragTo: thumb(slider, value: next, range: range))
    }

    @MainActor
    private func openExport(_ app: XCUIApplication) -> XCUIElement {
        let button = app.buttons["导出当前照片"]
        wait(button)
        button.tap()
        let slider = app.sliders["图像质量"]
        wait(slider)
        return slider
    }

    @MainActor
    private func filmEditor() -> XCUIApplication {
        let app = editor()
        let development = app.buttons["显影前"]
        wait(development)
        development.tap()
        let film = app.buttons["胶片"]
        wait(film)
        film.tap()
        return app
    }

    @MainActor
    private func expectLabel(_ element: XCUIElement, _ value: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        wait(element, file: file, line: line)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed,
                       "Expected label \(value), got \(element.label)", file: file, line: line)
    }

    private struct ThumbnailObservation: Decodable {
        struct EditorCaches: Decodable {
            struct Image: Decodable, Equatable {
                let path: String
                let sha256: String
                let modification: Double?
                let width: Int
                let height: Int
            }
            let original: Image
            let edited: Image
        }
        struct Audit: Decodable {
            let key: String
            let displayURL: String
            let expectedURL: String
            let jpegSHA256: String
            let referenceRGBSHA256: String
            let jpegModification: Double?
            let width: Int
            let height: Int
            let canvasWidth: Int
            let canvasHeight: Int
            let aspectMatches: Bool
            let rgbMeanAbsoluteError: Double
            let rgb95thError: Double
            let channelDifference: Double
            let baselineRGBMeanError: Double?
            let sourceIntact: Bool
            let protectedLibraryIntact: Bool
            let passed: Bool
        }
        let ready: Bool
        let working: Bool
        let stage: String
        let photoID: String?
        let filmStock: String?
        let currentKey: String?
        let previousKey: String?
        let reusedDiskBeforeSelect: Bool
        let publishedBeforePrepare: Bool
        let diskRendersBeforeSelect: Int
        let diskHitsBeforeSelect: Int
        let initialRendersBeforeSelect: Int
        let rapidKeys: [String]
        let audit: Audit?
        let repairedBeforeGalleryOrSelection: Bool
        let editorCaches: EditorCaches?
        let error: String?
    }

    @MainActor
    private func thumbnailState(_ app: XCUIApplication) throws -> ThumbnailObservation {
        let text = try XCTUnwrap(app.otherElements["thumbnail-experiment-state"].value as? String)
        return try JSONDecoder().decode(ThumbnailObservation.self, from: Data(text.utf8))
    }

    @MainActor
    private func waitThumbnail(_ app: XCUIApplication, stage: String, timeout: TimeInterval = 60) throws -> ThumbnailObservation {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.thumbnailState(app) else { return false }
            return state.error != nil || (state.ready && !state.working && state.stage == stage && state.audit != nil)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, "Thumbnail stage \(stage) did not finish")
        let observed = try thumbnailState(app)
        print("FILMSIM_THUMBNAIL \(stage) \(app.otherElements["thumbnail-experiment-state"].value ?? "")")
        XCTAssertNil(observed.error, "Thumbnail stage \(stage)")
        let audit = try XCTUnwrap(observed.audit)
        XCTAssertTrue(audit.passed && audit.aspectMatches && audit.sourceIntact && audit.protectedLibraryIntact)
        XCTAssertEqual(audit.displayURL, audit.expectedURL)
        XCTAssertEqual(audit.key, observed.currentKey)
        // Two independent renders of a tightly cropped frame resample grain
        // differently; a wrong stock or exposure is far larger than these bars.
        XCTAssertLessThan(audit.rgbMeanAbsoluteError, 0.035)
        XCTAssertLessThan(audit.rgb95thError, 0.12)
        return observed
    }

    @MainActor
    private func thumbnailScreenDifference(_ app: XCUIApplication, photoID: String) throws -> Double {
        let cell = app.buttons["library-photo-" + photoID]
        let reference = app.otherElements["thumbnail-reference-tile"]
        let cellFrame = cell.frame
        let width = (app.frame.width - 6) / 3
        // The thumbnail fills the cell. Descendant accessibility bounds can
        // include the unclipped UIImage, so use the grid's actual visible size.
        let visible = CGRect(x: cellFrame.midX - width / 2, y: cellFrame.midY - width / 0.86 / 2,
                             width: width, height: width / 0.86)
        let screenshot = app.screenshot().image
        let image = try XCTUnwrap(screenshot.cgImage)
        let scale = CGFloat(image.width) / app.frame.width
        func sample(_ frame: CGRect) throws -> [UInt8] {
            let center = frame.insetBy(dx: frame.width * 0.20, dy: frame.height * 0.20)
            let pixels = CGRect(x: (center.minX - app.frame.minX) * scale,
                y: (center.minY - app.frame.minY) * scale, width: center.width * scale, height: center.height * scale).integral
            let cropped = try XCTUnwrap(image.cropping(to: pixels))
            var bytes = [UInt8](repeating: 0, count: 32 * 32 * 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            try bytes.withUnsafeMutableBytes {
                let context = try XCTUnwrap(CGContext(data: $0.baseAddress!, width: 32, height: 32,
                    bitsPerComponent: 8, bytesPerRow: 32 * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.interpolationQuality = .high
                context.draw(cropped, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            }
            return bytes
        }
        let referenceFrame = reference.frame
        let referenceVisible = CGRect(x: referenceFrame.midX - width / 2,
            y: referenceFrame.midY - width / 0.86 / 2, width: width, height: width / 0.86)
        let a = try sample(visible), b = try sample(referenceVisible)
        func spatialRange(_ pixels: [UInt8]) -> Int {
            let values = stride(from: 0, to: pixels.count, by: 4).map {
                (Int(pixels[$0]) + Int(pixels[$0 + 1]) + Int(pixels[$0 + 2])) / 3
            }
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        // Two matching loading placeholders are not image agreement.
        guard spatialRange(a) > 6, spatialRange(b) > 6 else { return 1 }
        var difference = 0
        for pixel in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<3 { difference += abs(Int(a[pixel + channel]) - Int(b[pixel + channel])) }
        }
        return Double(difference) / Double(32 * 32 * 3 * 255)
    }

    @MainActor
    private func assertThumbnailScreen(_ app: XCUIApplication, state: ThumbnailObservation) throws {
        let id = try XCTUnwrap(state.photoID)
        let reference = app.otherElements["thumbnail-reference-tile"]
        wait(reference)
        capture(app, "edited-thumbnail-\(state.stage)-screen-probe")
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let error = try? self.thumbnailScreenDifference(app, photoID: id) else { return false }
            return error < 0.035
        }, object: nil)
        let result = XCTWaiter.wait(for: [expected], timeout: 15)
        let difference = try thumbnailScreenDifference(app, photoID: id)
        print("FILMSIM_THUMBNAIL_SCREEN \(state.stage) meanRGBError=\(difference) cell=\(app.buttons["library-photo-" + id].frame) reference=\(reference.frame)")
        XCTAssertEqual(result, .completed, "Visible gallery thumbnail differs from the actual current canvas reference")
        XCTAssertLessThan(difference, 0.035)
        capture(app, "edited-thumbnail-\(state.stage)-actual-gallery-and-canvas-reference")
    }

    @MainActor
    func testGalleryEditedThumbnailsMatchCanvasUndoRapidResetAndReload() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let prefix = "FilmSimExportExperiment-"
        let suffix = experimentName.hasPrefix(prefix) ? String(experimentName.dropFirst(prefix.count)) : experimentName
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-thumbnail-experiment", "FilmSimThumbnailExperiment-" + suffix]
        if ProcessInfo.processInfo.environment["FILMSIM_THUMBNAIL_ORIGINAL_MUTANT"] == "1" {
            app.launchArguments.append("--thumbnail-original-mutant")
        }
        configureMetalValidation(app)
        app.launch()
        let baseline = try waitThumbnail(app, stage: "baseline")
        XCTAssertGreaterThanOrEqual(baseline.initialRendersBeforeSelect, 1,
                                   "New gallery images must render a thumbnail before their first editor open")
        assertLibraryCellsFitTheirColumns(app, "thumbnail-gallery")
        try assertThumbnailScreen(app, state: baseline)

        app.buttons["thumbnail-apply-edited"].tap()
        let edited = try waitThumbnail(app, stage: "edited")
        XCTAssertEqual(edited.filmStock, "ilford_hp5_plus_400")
        XCTAssertNotEqual(edited.currentKey, baseline.currentKey)
        XCTAssertGreaterThan(try XCTUnwrap(edited.audit).width, try XCTUnwrap(edited.audit).height,
                             "The dramatic rotated crop did not reach the thumbnail")
        XCTAssertLessThan(try XCTUnwrap(edited.audit).channelDifference, 0.02, "The B&W film did not reach the thumbnail")
        try assertThumbnailScreen(app, state: edited)

        app.buttons["thumbnail-undo"].tap()
        let undone = try waitThumbnail(app, stage: "undo")
        XCTAssertEqual(undone.currentKey, baseline.currentKey)
        // The first open may use a JPEG snapshot while undo can use a live render.
        XCTAssertLessThan(try XCTUnwrap(undone.audit?.baselineRGBMeanError), 0.02)
        try assertThumbnailScreen(app, state: undone)

        app.buttons["thumbnail-rapid-edits"].tap()
        let rapid = try waitThumbnail(app, stage: "rapid")
        XCTAssertGreaterThanOrEqual(Set(rapid.rapidKeys).count, 7)
        XCTAssertEqual(rapid.currentKey, rapid.rapidKeys.last, "An obsolete request replaced the final edit's thumbnail")
        XCTAssertEqual(rapid.filmStock, "kodak_portra_400")
        try assertThumbnailScreen(app, state: rapid)

        app.buttons["thumbnail-reset"].tap()
        let reset = try waitThumbnail(app, stage: "reset")
        XCTAssertLessThan(try XCTUnwrap(reset.audit?.baselineRGBMeanError), 0.02)
        try assertThumbnailScreen(app, state: reset)

        app.buttons["thumbnail-apply-edited"].tap()
        let persisted = try waitThumbnail(app, stage: "edited")
        XCTAssertEqual(persisted.currentKey, edited.currentKey)
        let before = try XCTUnwrap(persisted.audit)
        app.terminate(); app.launch()
        let reloaded = try waitThumbnail(app, stage: "reloaded")
        XCTAssertTrue(reloaded.publishedBeforePrepare,
                      "Restart showed the ungraded import preview before the edited thumbnail was published")
        XCTAssertTrue(reloaded.reusedDiskBeforeSelect, "Restart did not use the matching disk cache before selecting the photo")
        XCTAssertEqual(reloaded.diskRendersBeforeSelect, 0, "Disk reuse unexpectedly ran the thumbnail render path")
        // A launch that publishes the disk thumbnail before the first cell asks
        // performs even less work than a worker cache hit, so either path is a
        // valid reuse; the zero-render assertion above is the real check.
        XCTAssertGreaterThanOrEqual(reloaded.diskHitsBeforeSelect + (reloaded.publishedBeforePrepare ? 1 : 0), 1)
        XCTAssertEqual(reloaded.currentKey, persisted.currentKey)
        XCTAssertEqual(reloaded.audit?.jpegSHA256, before.jpegSHA256)
        XCTAssertEqual(reloaded.audit?.jpegModification, before.jpegModification, "A disk hit rewrote the JPEG")
        try assertThumbnailScreen(app, state: reloaded)
    }

    /// Use a fresh FilmSimThumbnailExperiment-<UUID> with Fixtures/source.dng.
    @MainActor
    func testThumbnailColdStartRepairsAllSizesAndKeepsOriginalFixed() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let prefix = "FilmSimExportExperiment-"
        let suffix = experimentName.hasPrefix(prefix) ? String(experimentName.dropFirst(prefix.count)) : experimentName
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-thumbnail-experiment", "FilmSimThumbnailExperiment-" + UUID().uuidString,
                               "--thumbnail-cold-start-repair", "--thumbnail-cold-start-fixture", suffix]
        configureMetalValidation(app)
        app.launch()

        let baseline = try waitThumbnail(app, stage: "baseline", timeout: 90)
        XCTAssertTrue(baseline.repairedBeforeGalleryOrSelection,
                      "Cold launch did not repair corrupt gallery/original files and a missing edited snapshot before any grid or editor request")
        let initial = try XCTUnwrap(baseline.editorCaches)
        try assertThumbnailScreen(app, state: baseline)

        app.buttons["thumbnail-apply-edited"].tap()
        let changed = try waitThumbnail(app, stage: "edited")
        let edited = try XCTUnwrap(changed.editorCaches)
        XCTAssertEqual(edited.original, initial.original, "Crop, rotation, RAW white balance and grading rewrote the original")
        XCTAssertNotEqual(edited.edited.path, initial.edited.path)
        XCTAssertNotEqual(edited.edited.sha256, initial.edited.sha256)
        XCTAssertNotEqual(edited.edited.width * initial.edited.height, initial.edited.width * edited.edited.height)
        try assertThumbnailScreen(app, state: changed)

        app.buttons["thumbnail-undo"].tap()
        let undone = try XCTUnwrap(try waitThumbnail(app, stage: "undo").editorCaches)
        XCTAssertEqual(undone.original, initial.original)
        XCTAssertEqual(undone.edited.path, initial.edited.path)

        app.buttons["thumbnail-apply-edited"].tap()
        _ = try waitThumbnail(app, stage: "edited")
        app.buttons["thumbnail-reset"].tap()
        let reset = try XCTUnwrap(try waitThumbnail(app, stage: "reset").editorCaches)
        XCTAssertEqual(reset.original, initial.original)
        XCTAssertEqual(reset.edited.width, initial.edited.width)
        XCTAssertEqual(reset.edited.height, initial.edited.height)

        app.terminate(); app.launch()
        let reopened = try waitThumbnail(app, stage: "reloaded")
        XCTAssertTrue(reopened.reusedDiskBeforeSelect)
        XCTAssertEqual(reopened.editorCaches?.original, initial.original)
        XCTAssertEqual(reopened.editorCaches?.edited, reset.edited)
    }

    private struct LibraryOrderObservation: Decodable {
        struct Record: Decodable {
            let role: String
            let id: String
            let addedAt: Double
            let capturedAt: Double?
        }
        struct Native: Decodable {
            let oldID: String
            let newID: String
            let oldCreation: Double
            let newCreation: Double
            let oldModification: Double
            let newModification: Double
        }
        let ready: Bool
        let filter: String
        let records: [Record]
        let expectedAll: [String]
        let expectedFavorites: [String]
        let expectedRAW: [String]
        let backingIDs: [String]
        let native: Native?
        let auditVersion: Int
        let auditPassed: Bool?
        let seededThumbnails: Int
        let error: String?
    }

    @MainActor
    private func libraryOrderState(_ app: XCUIApplication) throws -> LibraryOrderObservation {
        let text = try XCTUnwrap(app.otherElements["library-order-state"].value as? String)
        return try JSONDecoder().decode(LibraryOrderObservation.self, from: Data(text.utf8))
    }

    @MainActor
    private func waitLibraryOrder(_ app: XCUIApplication, _ label: String,
                                  matches: @escaping (LibraryOrderObservation) -> Bool) throws -> LibraryOrderObservation {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.libraryOrderState(app) else { return false }
            return state.error != nil || matches(state)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 45), .completed, label)
        let state = try libraryOrderState(app)
        print("FILMSIM_LIBRARY_ORDER \(label) \(app.otherElements["library-order-state"].value ?? "")")
        XCTAssertNil(state.error, label)
        return state
    }

    @MainActor
    private func orderingExperiment() -> XCUIApplication {
        let prefix = "FilmSimExportExperiment-"
        let suffix = experimentName.hasPrefix(prefix) ? String(experimentName.dropFirst(prefix.count)) : experimentName
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-library-order-experiment", "FilmSimLibraryOrderExperiment-" + suffix]
        app.launchEnvironment["FILMSIM_PHOTO_PICKER_DIAGNOSTICS"] = "1"
        app.launch()
        return app
    }

    /// Check the actual rendered cell coordinates, independently of any model
    /// sort helper or an accessibility list's enumeration order.
    @MainActor
    private func visualOrder(_ app: XCUIApplication, prefix: String, ids: [String]) -> [String] {
        let elements = ids.map { ($0, app.buttons[prefix + $0]) }
        for (_, element) in elements {
            wait(element)
            XCTAssertTrue(element.isHittable, "Expected sorted cell is not visible in the real grid")
        }
        let ordered = elements.sorted { left, right in
            let a = left.1.frame, b = right.1.frame
            if abs(a.midY - b.midY) > 4 { return a.midY < b.midY }
            return a.midX < b.midX
        }
        let frames: [[String: Any]] = ordered.map { id, element in
            let frame = element.frame
            return ["id": id, "x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height]
        }
        if let data = try? JSONSerialization.data(withJSONObject: frames, options: [.sortedKeys]) {
            print("FILMSIM_LIBRARY_ORDER_FRAMES \(prefix) \(String(decoding: data, as: UTF8.self))")
        }
        return ordered.map(\.0)
    }

    /// A gallery cell is one grid column wide and one cell tall, whatever
    /// aspect the photo inside it has. Regression for the aspect-fill
    /// overflow: `Image.scaledToFill()` reports the filled image's size, so a
    /// 3:2 landscape used to stretch its cell's frame to ~230 points (and a
    /// square pushed the leading edge to -10) inside a 132-point column.
    /// `.clipped()` then hid only the drawing while the overflow kept
    /// capturing taps, so a tap on a neighbour opened the wrong photo.
    /// Accessibility frames are the interactive region, so they prove it.
    @MainActor
    private func assertLibraryCellsFitTheirColumns(_ app: XCUIApplication, _ label: String) {
        let cells = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-"))
        let frames = cells.allElementsBoundByIndex.filter(\.exists).map { ($0.identifier, $0.frame) }
        XCTAssertFalse(frames.isEmpty, "\(label): no gallery cells found")
        let column = (app.frame.width - 6) / 3
        for (identifier, frame) in frames {
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX - 0.5,
                                        "\(label): \(identifier) starts left of its grid column")
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX + 0.5,
                                     "\(label): \(identifier) ends right of the window")
            XCTAssertEqual(frame.width, column, accuracy: 1,
                           "\(label): \(identifier) is wider than its grid column; its overflowing image would take a neighbour's tap")
            XCTAssertEqual(frame.height, column / 0.86, accuracy: 1,
                           "\(label): \(identifier) is taller than its gallery row")
        }
    }

    @MainActor
    func testInternalAlbumNewestAddedFirstAcrossFiltersAndRelaunch() throws {
        continueAfterFailure = false
        let app = orderingExperiment()
        let state = try waitLibraryOrder(app, "added-order-fixtures-ready") { $0.ready }
        XCTAssertEqual(state.records.count, 4)
        let a = try XCTUnwrap(state.records.first { $0.role == "A" })
        let b = try XCTUnwrap(state.records.first { $0.role == "B" })
        XCTAssertGreaterThan(try XCTUnwrap(a.capturedAt), try XCTUnwrap(b.capturedAt), "The test needs contradictory real EXIF dates")
        XCTAssertLessThan(a.addedAt, b.addedAt, "The old shot must be newer by its App-added date")
        XCTAssertEqual(visualOrder(app, prefix: "library-photo-", ids: state.expectedAll), state.expectedAll,
                       "Internal album is not newest-added first; equal timestamps must remain deterministic")
        assertLibraryCellsFitTheirColumns(app, "added-order")
        capture(app, "library-order-added-date-overrides-exif-and-ties")

        app.buttons["已收藏"].tap()
        _ = try waitLibraryOrder(app, "favorite-filter-added-order") { $0.filter == "已收藏" }
        XCTAssertEqual(visualOrder(app, prefix: "library-photo-", ids: state.expectedFavorites), state.expectedFavorites)
        XCTAssertFalse(app.buttons["library-photo-" + b.id].exists, "Favorites retained a non-favorite cell")
        capture(app, "library-order-favorites-newest-added-first")

        app.buttons["RAW"].tap()
        _ = try waitLibraryOrder(app, "raw-filter-added-order") { $0.filter == "RAW" }
        XCTAssertEqual(visualOrder(app, prefix: "library-photo-", ids: state.expectedRAW), state.expectedRAW)
        XCTAssertFalse(app.buttons["library-photo-" + a.id].exists, "RAW filter retained a PNG fixture")
        capture(app, "library-order-real-dng-filter-newest-added-first")
        app.buttons["全部照片"].tap()
        let version = try libraryOrderState(app).auditVersion
        app.buttons["library-order-audit"].tap()
        _ = try waitLibraryOrder(app, "added-dates-durable-normal-library-protected") {
            $0.auditVersion > version && $0.auditPassed == true
        }
        app.terminate(); app.launch()
        let reloaded = try waitLibraryOrder(app, "added-order-reloaded") { $0.ready }
        XCTAssertEqual(reloaded.backingIDs, state.backingIDs, "Display sorting rewrote the persisted backing order")
        XCTAssertEqual(reloaded.records.map(\.addedAt), state.records.map(\.addedAt), "App-added timestamps changed on load")
        XCTAssertEqual(visualOrder(app, prefix: "library-photo-", ids: reloaded.expectedAll), state.expectedAll)
        // The first frame after a relaunch must already show the developed
        // thumbnails that are on disk, not the ungraded import previews.
        XCTAssertEqual(reloaded.seededThumbnails, reloaded.records.count,
                       "A relaunch showed import previews before the edited thumbnails were published")
        capture(app, "library-order-relaunch-keeps-newest-added-first")
    }

    @MainActor
    func testPhotoPickerNewestAddedFirstIgnoresShotAndEditDates() throws {
        continueAfterFailure = false
        let app = orderingExperiment()
        _ = try waitLibraryOrder(app, "picker-order-fixtures-ready") { $0.ready }
        let create = app.buttons["library-order-create-picker-assets"]
        wait(create)
        if create.isEnabled { create.tap() }
        let prepared = try waitLibraryOrder(app, "native-photokit-old-shot-modified-later") { $0.native != nil }
        let native = try XCTUnwrap(prepared.native)
        XCTAssertLessThan(native.oldCreation, native.newCreation)
        XCTAssertGreaterThan(native.oldModification, native.newModification,
                             "A real native modification timestamp must contradict shooting-date order")
        app.buttons["library-order-open-picker"].tap()
        let old = app.buttons["photo-picker-asset-" + native.oldID]
        let new = app.buttons["photo-picker-asset-" + native.newID]
        wait(old); wait(new)
        let thumbnails = app.otherElements["photo-picker-thumbnail-state"]
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = thumbnails.value as? String else { return false }
            return value.contains(native.oldID) && value.contains(native.newID)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 30), .completed,
                       "Real picker cells need actual bounded thumbnails before the visual order check")
        // The old shot is created first and edited afterwards; the new shot is
        // added to the library a second later. The picker follows addition order,
        // so the newer addition leads even though its shot and edit dates are
        // both older than the old shot's edit.
        XCTAssertEqual(visualOrder(app, prefix: "photo-picker-asset-", ids: [native.oldID, native.newID]),
                       [native.newID, native.oldID],
                       "Picker used shooting or modification time instead of library addition order")
        capture(app, "photo-picker-newest-added-first")
        app.buttons["取消"].tap()
        let version = try libraryOrderState(app).auditVersion
        app.buttons["library-order-audit"].tap()
        _ = try waitLibraryOrder(app, "picker-order-did-not-mutate-normal-or-app-library") {
            $0.auditVersion > version && $0.auditPassed == true
        }
    }

    private struct CameraWorkflowObservation: Decodable {
        struct Audit: Decodable {
            let photoIDs: [String]
            let fixtureIntact: Bool
            let internalOriginalMatches: Bool
            let thumbnailExists: Bool
            let nativeDimensionsMatch: Bool
            let isRAW: Bool
            let width: Int
            let height: Int
            let filmStock: String?
            let photoSaveStatus: String?
            let protectedLibraryIntact: Bool
            let nativePhotosOriginalMatches: Bool?
            let nativePhotosAssetID: String?
            let previewReady: Bool
            let passed: Bool
        }
        let ready: Bool
        let captureID: String?
        let acceptedPhotoID: String?
        let pending: Bool
        let photoIDs: [String]
        let selectedID: String?
        let previewReady: Bool
        let filmStock: String?
        let photoSaveStatus: String?
        let auditVersion: Int
        let audit: Audit?
        let error: String?
    }

    @MainActor
    private func cameraWorkflowState(_ app: XCUIApplication) throws -> CameraWorkflowObservation {
        let text = try XCTUnwrap(app.otherElements["capture-workflow-state"].value as? String)
        return try JSONDecoder().decode(CameraWorkflowObservation.self, from: Data(text.utf8))
    }

    @MainActor
    private func waitCameraWorkflow(_ app: XCUIApplication, _ label: String,
                                    matches: @escaping (CameraWorkflowObservation) -> Bool) throws -> CameraWorkflowObservation {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let observed = try? self.cameraWorkflowState(app) else { return false }
            return matches(observed)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 90), .completed, label)
        let state = try cameraWorkflowState(app)
        print("FILMSIM_CAMERA_WORKFLOW \(label) \(app.otherElements["capture-workflow-state"].value ?? "")")
        XCTAssertNil(state.error, label)
        return state
    }

    @MainActor
    func testCapturedDNGWorkflowPersistsAndOpensEditor() throws {
        continueAfterFailure = false
        let prefix = "FilmSimExportExperiment-"
        let suffix = experimentName.hasPrefix(prefix) ? String(experimentName.dropFirst(prefix.count)) : experimentName
        let name = "FilmSimCaptureExperiment-" + suffix
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-capture-experiment", name]
        app.launch()
        let initial = try waitCameraWorkflow(app, "isolated-capture-ready") { $0.ready }
        XCTAssertTrue(initial.photoIDs.isEmpty, "Use a fresh named fixture directory for each workflow run")
        let id = try XCTUnwrap(initial.captureID)
        let handoff = app.buttons["capture-workflow-handoff"]
        wait(handoff)
        XCTAssertTrue(handoff.isHittable)
        handoff.tap()
        let captured = try waitCameraWorkflow(app, "staged-dng-committed-and-previewed") {
            $0.acceptedPhotoID == id && $0.selectedID == id && $0.previewReady && !$0.pending
        }
        XCTAssertEqual(captured.photoIDs, [id])
        wait(app.buttons["返回图库"])
        capture(app, "capture-workflow-direct-editor-real-metal-preview")

        app.buttons["film-category-blackAndWhite"].tap()
        let hp5 = app.buttons["film-inline-ilford_hp5_plus_400"]
        wait(hp5)
        hp5.tap()
        expectLabel(app.staticTexts["film-selected-stock"], "Ilford HP5 Plus 400")
        _ = try waitCameraWorkflow(app, "captured-photo-edit-preview-ready") {
            $0.filmStock == "ilford_hp5_plus_400" && $0.previewReady
        }
        let version = try cameraWorkflowState(app).auditVersion
        app.buttons["capture-workflow-audit"].tap()
        let audited = try waitCameraWorkflow(app, "captured-original-and-edits-durable") {
            $0.auditVersion > version && $0.audit?.passed == true
        }
        let audit = try XCTUnwrap(audited.audit)
        XCTAssertEqual(audit.photoIDs, [id])
        XCTAssertTrue(audit.fixtureIntact && audit.internalOriginalMatches)
        XCTAssertTrue(audit.thumbnailExists && audit.nativeDimensionsMatch && audit.isRAW)
        XCTAssertGreaterThan(audit.width, 0); XCTAssertGreaterThan(audit.height, 0)
        XCTAssertTrue(audit.protectedLibraryIntact && audit.previewReady)
        XCTAssertEqual(audit.photoSaveStatus, "notRequested", "Workflow injection must not create Photos assets")
        XCTAssertEqual(audit.filmStock, "ilford_hp5_plus_400")

        app.buttons["返回图库"].tap()
        _ = try waitCameraWorkflow(app, "capture-back-in-library") { $0.selectedID == nil && $0.photoIDs == [id] }
        app.terminate()
        app.launch()
        _ = try waitCameraWorkflow(app, "captured-library-survives-relaunch") {
            $0.ready && $0.photoIDs == [id] && $0.selectedID == nil
        }
        let cell = app.buttons["library-photo-" + id]
        wait(cell)
        cell.tap()
        _ = try waitCameraWorkflow(app, "captured-raw-and-edit-reopen-after-relaunch") {
            $0.selectedID == id && $0.previewReady && $0.filmStock == "ilford_hp5_plus_400"
        }
        expectLabel(app.staticTexts["film-selected-stock"], "Ilford HP5 Plus 400")
        capture(app, "capture-workflow-relaunch-preserves-original-and-edit")
    }

    private struct CameraReviewObservation: Decodable {
        struct Lifecycle: Decodable {
            let event: String
            let state: String
            let applicationState: Int
        }
        let ready: Bool
        let showsCamera: Bool
        let lastCaptureID: String?
        let history: [String]
        let photoIDs: [String]
        let libraryIDs: [String]
        let originalsCount: Int
        let awaitingIDs: [String]
        let stagedFileExists: Bool
        let photoAuthorizations: Int
        let photoSaves: Int
        let handoffRequests: Int
        let selectedID: String?
        let previewReady: Bool
        let filmStock: String?
        let committedCrop: [Double]?
        let auditVersion: Int
        let fixtureIntact: Bool
        let retainedRawMatches: Bool?
        let committedRawMatches: Bool?
        let cameraControllerState: String?
        let cameraLifecycle: [Lifecycle]?
        let discardInFlight: Bool?
        let layoutOrientation: Int?
        let error: String?
    }

    @MainActor
    private func cameraReviewState(_ app: XCUIApplication) throws -> CameraReviewObservation {
        let element = app.descendants(matching: .any).matching(identifier: "camera-review-fixture-state").firstMatch
        return try JSONDecoder().decode(CameraReviewObservation.self, from: Data((element.value as? String ?? "{}").utf8))
    }

    @MainActor
    @discardableResult
    private func waitCameraReview(_ app: XCUIApplication, _ label: String,
                                 matches: @escaping (CameraReviewObservation) -> Bool) throws -> CameraReviewObservation {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.cameraReviewState(app) else { return false }
            return matches(state)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 45), .completed, label)
        let state = try cameraReviewState(app)
        print("FILMSIM_CAMERA_REVIEW \(label) " + (app.descendants(matching: .any).matching(identifier: "camera-review-fixture-state").firstMatch.value as? String ?? "{}"))
        XCTAssertNil(state.error, label + ": " + (state.error ?? ""))
        return state
    }

    @MainActor
    private func cameraReviewExperiment(_ scenario: String) throws -> XCUIApplication {
        let key = "FILMSIM_CAMERA_REVIEW_" + scenario + "_FIXTURE_NAME"
        let name = try XCTUnwrap(ProcessInfo.processInfo.environment[key], "Pass --camera-review-fixture /path/to/real.dng to the runner")
        XCTAssertTrue(name.hasPrefix("FilmSimCameraReviewExperiment-"))
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-capture-review-experiment", name]
        if scenario == "RETAKE" {
            app.launchArguments.append(contentsOf: ["--filmsim-review-framing-crop", "--filmsim-review-retake-busy"])
        }
        app.launch()
        try waitCameraReview(app, "review-fixture-\(scenario)-ready") { $0.ready }
        return app
    }

    @MainActor
    private func assertUnconfirmed(_ state: CameraReviewObservation, id: String) {
        XCTAssertEqual(state.awaitingIDs, [id]); XCTAssertTrue(state.stagedFileExists)
        XCTAssertTrue(state.photoIDs.isEmpty); XCTAssertTrue(state.libraryIDs.isEmpty)
        XCTAssertEqual(state.originalsCount, 0)
        XCTAssertEqual(state.photoAuthorizations, 0); XCTAssertEqual(state.photoSaves, 0)
        XCTAssertEqual(state.handoffRequests, 0)
    }

    @MainActor
    private func assertRealReviewVisible(_ app: XCUIApplication, name: String) throws {
        let preview = app.descendants(matching: .any).matching(identifier: "camera-review-preview").firstMatch
        let confirm = app.buttons["camera-review-confirm"], retake = app.buttons["camera-review-retake"]
        wait(preview); wait(confirm); wait(retake)
        wait(app.images["已拍摄的 DNG 原片"])
        XCTAssertTrue(confirm.isHittable && retake.isHittable)
        XCTAssertFalse(confirm.frame.intersects(retake.frame))
        XCTAssertTrue(app.frame.contains(confirm.frame) && app.frame.contains(retake.frame), "Review actions are clipped")
        XCTAssertGreaterThan(preview.frame.height, app.frame.height*0.55)
        // Independent screenshot pixels prove the actual RAW preview drew. A
        // loading indicator/black placeholder cannot satisfy this variation.
        let center = preview.frame.insetBy(dx: preview.frame.width*0.18, dy: preview.frame.height*0.20)
        let patch = min(center.width, center.height)/7
        var means: [Double] = []
        for row in 0..<3 { for column in 0..<3 {
            let sample = CGRect(x: center.minX + CGFloat(column)*max(1, center.width-patch)/2,
                                y: center.minY + CGFloat(row)*max(1, center.height-patch)/2, width: patch, height: patch)
            means.append(try screenshotRGB(app, frame: sample).reduce(0,+)/3)
        } }
        let spread = (means.max() ?? 0)-(means.min() ?? 0)
        XCTAssertGreaterThan(spread, 0.05, "Real DNG review is blank or flat: \(means)")
        print("FILMSIM_CAMERA_REVIEW_PIXELS \(name) preview=\(preview.frame) confirm=\(confirm.frame) retake=\(retake.frame) spread=\(spread)")
        capture(app, name)
        let green = try reviewGreenGlyphFraction(app, frame: confirm.frame)
        print("FILMSIM_CAMERA_REVIEW_ACTIONS \(name) confirm=\(confirm.frame) retake=\(retake.frame) greenFraction=\(green) confirmValue=\(String(describing: confirm.value)) retakeValue=\(String(describing: retake.value))")
        XCTAssertEqual(confirm.frame.width, 72, accuracy: 1, "Confirm has not moved into the72pt shutter circle")
        XCTAssertEqual(confirm.frame.height, 72, accuracy: 1)
        XCTAssertGreaterThan(green, 0.01, "Confirm does not render a green check/circle")
        XCTAssertEqual(confirm.value as? String, "就绪")
        XCTAssertEqual(retake.value as? String, "就绪")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-review-saving-progress").firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-review-retaking-progress").firstMatch.exists)
    }

    @MainActor
    private func reviewGreenGlyphFraction(_ app: XCUIApplication, frame: CGRect) throws -> Double {
        let image = try screenshotCropped(app, frame: frame)
        var pixels = [UInt8](repeating: 0, count: image.width*image.height*4)
        let decoded = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        XCTAssertTrue(decoded)
        var greenPixels = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i])/255, g = Double(pixels[i+1])/255, b = Double(pixels[i+2])/255
            if g > 0.45 && g-r > 0.15 && g-b > 0.08 { greenPixels += 1 }
        }
        return Double(greenPixels)/Double(image.width*image.height)
    }

    private func assertReviewSlotFrames(confirm: CGRect, retake: CGRect, shutter: CGRect, lens: CGRect, name: String) {
        for (actual, expected) in [(confirm, shutter), (retake, lens)] {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, "Review action shifted from its live capture slot")
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1)
            XCTAssertEqual(actual.width, expected.width, accuracy: 1)
            XCTAssertEqual(actual.height, expected.height, accuracy: 1)
        }
        print("FILMSIM_CAMERA_REVIEW_SLOTS \(name) confirm=\(confirm) liveShutter=\(shutter) retake=\(retake) liveLens=\(lens)")
    }

    @MainActor
    private func reviewContentSignature(_ app: XCUIApplication) throws -> [Double] {
        let preview = app.descendants(matching: .any).matching(identifier: "camera-review-preview").firstMatch
        let image = try screenshotCropped(app, frame: preview.frame)
        var bytes = [UInt8](repeating: 0, count: image.width*image.height*4)
        let decoded = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)); return true
        }
        XCTAssertTrue(decoded)
        // Detect only the outer pure-black fit bars. No app state or claimed
        // orientation supplies the expected direction of the photographed scene.
        var minX = image.width, minY = image.height, maxX = 0, maxY = 0
        for y in 0..<image.height { for x in 0..<image.width {
            let index = (y*image.width+x)*4
            if max(bytes[index], bytes[index+1], bytes[index+2]) > 18 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        } }
        XCTAssertGreaterThan(maxX-minX, 100); XCTAssertGreaterThan(maxY-minY, 100)
        return (0..<32*32).map { index in
            let x = minX + (2*(index%32)+1)*(maxX-minX)/64
            let y = minY + (2*(index/32)+1)*(maxY-minY)/64
            let offset = (y*image.width+x)*4
            return (Double(bytes[offset])+Double(bytes[offset+1])+Double(bytes[offset+2]))/(255*3)
        }
    }

    private func quarterTurnErrors(reference: [Double], actual: [Double]) -> [Double] {
        (0..<4).map { quarter in
            (0..<32*32).reduce(0.0) { sum, index in
                let x = index%32, y = index/32
                let other: Int
                switch quarter {
                case 1: other = (31-x)*32+y
                case 2: other = (31-y)*32+(31-x)
                case 3: other = x*32+(31-y)
                default: other = index
                }
                return sum + abs(reference[index]-actual[other])/Double(32*32)
            }
        }
    }

    @MainActor
    func testCameraReviewPreviewTracksPhysicalOrientation() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraReviewExperiment("ORIENTATION")
        app.buttons["camera-review-fixture-stage"].tap()
        wait(app.images["已拍摄的 DNG 原片"])
        let portrait = try reviewContentSignature(app)
        capture(app, "camera-review-direction-reference-portrait")
        let region = app.descendants(matching: .any).matching(identifier: "camera-review-preview").firstMatch.frame
        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            RunLoop.current.run(until: Date().addingTimeInterval(0.7))
            let errors = quarterTurnErrors(reference: portrait, actual: try reviewContentSignature(app))
            print("FILMSIM_CAMERA_REVIEW_ORIENTATION physical=\(physical.rawValue) quarterTurnMAE=\(errors)")
            capture(app, "camera-review-direction-physical-\(physical.rawValue)")
            let rotatedError = min(errors[1], errors[3])
            XCTAssertLessThan(rotatedError, 0.045, "The displayed source did not rotate by a quarter turn with the physical camera")
            XCTAssertLessThan(rotatedError, errors[0]*0.55, "Image pixels stayed fixed while only labels rotated")
            let after = app.descendants(matching: .any).matching(identifier: "camera-review-preview").firstMatch.frame
            XCTAssertEqual(after, region, "The review viewport moved instead of rotating only its contents")
            XCTAssertTrue(app.buttons["camera-review-confirm"].isHittable && app.buttons["camera-review-retake"].isHittable)
        }
        app.buttons["camera-close"].tap()
        let closed = try waitCameraReview(app, "orientation-inspection-deletes-unconfirmed-native-source") {
            !$0.showsCamera && $0.awaitingIDs.isEmpty && !$0.stagedFileExists
        }
        XCTAssertTrue(closed.photoIDs.isEmpty && closed.libraryIDs.isEmpty)
        XCTAssertEqual(closed.originalsCount, 0)
        XCTAssertEqual(closed.photoAuthorizations, 0); XCTAssertEqual(closed.photoSaves, 0)
    }

    @MainActor
    func testCameraReviewRetakeThenConfirmUsesProductionEditor() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraReviewExperiment("RETAKE")
        XCTAssertTrue(try cameraReviewState(app).photoIDs.isEmpty)
        app.buttons["camera-review-fixture-stage"].tap()
        wait(app.buttons["camera-review-retake"])
        let pending = try waitCameraReview(app, "first-RAW-awaits-confirmation") { $0.awaitingIDs.count == 1 && $0.stagedFileExists }
        let first = try XCTUnwrap(pending.lastCaptureID)
        assertUnconfirmed(pending, id: first)
        XCTAssertEqual(pending.cameraControllerState, "idle", "Injected completed capture must start with its camera stopped")
        try assertRealReviewVisible(app, name: "camera-review-portrait-real-RAW-awaiting-confirmation")
        let portraitConfirm = app.buttons["camera-review-confirm"].frame
        let portraitRetake = app.buttons["camera-review-retake"].frame
        XCUIDevice.shared.orientation = .landscapeLeft
        RunLoop.current.run(until: Date().addingTimeInterval(0.7))
        XCTAssertLessThan(app.frame.width, app.frame.height, "Review layout rotated with physical device")
        try assertRealReviewVisible(app, name: "camera-review-physical-landscape-real-RAW-and-unclipped-actions")
        let landscapeConfirm = app.buttons["camera-review-confirm"].frame
        let landscapeRetake = app.buttons["camera-review-retake"].frame
        XCUIDevice.shared.orientation = .landscapeRight
        try waitCameraReview(app, "review-actions-follow-right-gravity") { $0.layoutOrientation == UIDeviceOrientation.landscapeRight.rawValue }
        try assertRealReviewVisible(app, name: "camera-review-physical-right-real-RAW-and-actions")
        let rightConfirm = app.buttons["camera-review-confirm"].frame
        let rightRetake = app.buttons["camera-review-retake"].frame
        assertUnconfirmed(try cameraReviewState(app), id: first)
        app.buttons["camera-review-retake"].tap()
        let inFlight = try waitCameraReview(app, "delayed-retake-is-actually-in-flight") { $0.discardInFlight == true }
        assertUnconfirmed(inFlight, id: first)
        let busyRetake = app.descendants(matching: .any).matching(identifier: "camera-review-retake").firstMatch
        let readyConfirm = app.descendants(matching: .any).matching(identifier: "camera-review-confirm").firstMatch
        XCTAssertEqual(busyRetake.value as? String, "重拍中")
        XCTAssertEqual(readyConfirm.value as? String, "就绪", "Retaking incorrectly changed confirmation into saving")
        XCTAssertFalse(readyConfirm.isEnabled, "Confirmation remains actionable during durable discard")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "camera-review-retaking-progress").firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-review-saving-progress").firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "保存中")).firstMatch.exists)
        capture(app, "camera-review-retaking-only-confirm-stays-ready")
        wait(app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch)
        let discarded = try waitCameraReview(app, "retake-discards-only-unconfirmed-RAW") { $0.awaitingIDs.isEmpty && !$0.stagedFileExists }
        XCTAssertTrue(discarded.photoIDs.isEmpty && discarded.libraryIDs.isEmpty)
        XCTAssertEqual(discarded.originalsCount, 0); XCTAssertEqual(discarded.photoSaves, 0)
        XCTAssertEqual(discarded.photoAuthorizations, 0); XCTAssertEqual(discarded.handoffRequests, 0)
        try waitCameraReview(app, "retake-resumes-only-visible-live-camera") { $0.cameraControllerState == "running" }
        XCTAssertTrue(app.buttons["camera-capture"].isEnabled, "Retaking left the next live shutter disabled")
        assertReviewSlotFrames(confirm: rightConfirm, retake: rightRetake,
            shutter: app.buttons["camera-capture"].frame, lens: app.buttons["camera-lens-picker"].frame, name: "landscape-right")
        XCUIDevice.shared.press(.home)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertTrue(app.state == .runningBackground || app.state == .runningBackgroundSuspended)
        app.activate()
        let resumed = try waitCameraReview(app, "retake-background-stop-and-foreground-resume") {
            $0.cameraControllerState == "running" && ($0.cameraLifecycle ?? []).contains { $0.event == "background" && $0.state == "idle" }
        }
        XCTAssertFalse((resumed.cameraLifecycle ?? []).contains { $0.applicationState == 2 && $0.state == "running" },
                       "The controller restarted while the application was in the background")
        XCTAssertTrue(resumed.photoIDs.isEmpty && resumed.awaitingIDs.isEmpty)
        XCUIDevice.shared.orientation = .landscapeLeft
        try waitCameraReview(app, "retake-live-left-slot-reference") { $0.layoutOrientation == UIDeviceOrientation.landscapeLeft.rawValue }
        assertReviewSlotFrames(confirm: landscapeConfirm, retake: landscapeRetake,
            shutter: app.buttons["camera-capture"].frame, lens: app.buttons["camera-lens-picker"].frame, name: "landscape-left")
        XCUIDevice.shared.orientation = .portrait
        try waitCameraReview(app, "retake-live-returns-to-portrait-for-slot-reference") { $0.layoutOrientation == UIDeviceOrientation.portrait.rawValue }
        let livePortraitShutter = app.buttons["camera-capture"].frame
        let livePortraitLens = app.buttons["camera-lens-picker"].frame
        assertReviewSlotFrames(confirm: portraitConfirm, retake: portraitRetake,
            shutter: livePortraitShutter, lens: livePortraitLens, name: "portrait")
        app.buttons["camera-close"].tap()
        XCUIDevice.shared.orientation = .portrait
        wait(app.buttons["camera-review-fixture-stage"])
        app.buttons["camera-review-fixture-stage"].tap()
        wait(app.buttons["camera-review-confirm"])
        let secondState = try waitCameraReview(app, "second-RAW-awaits-confirmation") { $0.awaitingIDs.count == 1 && $0.lastCaptureID != first }
        let second = try XCTUnwrap(secondState.lastCaptureID)
        assertUnconfirmed(secondState, id: second)
        XCTAssertEqual(secondState.cameraControllerState, "idle")
        XCTAssertEqual(secondState.discardInFlight, false)
        try assertRealReviewVisible(app, name: "camera-review-next-shot-clears-retake-state")
        assertReviewSlotFrames(confirm: app.buttons["camera-review-confirm"].frame, retake: app.buttons["camera-review-retake"].frame,
            shutter: livePortraitShutter, lens: livePortraitLens, name: "next-shot-portrait")
        app.buttons["camera-review-confirm"].tap()
        wait(app.buttons["返回图库"], timeout: 60)
        let accepted = try waitCameraReview(app, "explicit-confirm-produces-one-photo-and-Photos-request") {
            $0.selectedID == second && $0.previewReady && $0.photoSaves == 1 && $0.libraryIDs == [second]
        }
        XCTAssertEqual(accepted.photoIDs, [second]); XCTAssertEqual(accepted.originalsCount, 1)
        XCTAssertTrue(accepted.awaitingIDs.isEmpty); XCTAssertEqual(accepted.photoAuthorizations, 1)
        XCTAssertEqual(accepted.handoffRequests, 1)
        XCTAssertEqual(accepted.committedCrop, [0.25, 0.25, 0.5, 0.5], "Editor lost the camera's 2× framing crop")
        app.buttons["film-category-blackAndWhite"].tap()
        app.buttons["film-inline-ilford_hp5_plus_400"].tap()
        expectLabel(app.staticTexts["film-selected-stock"], "Ilford HP5 Plus 400")
        app.buttons["camera-review-fixture-audit"].tap()
        let audited = try waitCameraReview(app, "confirmed-original-byte-identical-and-edit-flushed") {
            $0.auditVersion > 0 && $0.fixtureIntact && $0.committedRawMatches == true && $0.filmStock == "ilford_hp5_plus_400"
        }
        XCTAssertEqual(audited.photoSaves, 1)
        capture(app, "camera-review-confirm-opens-production-editor-with-persisted-edit")
        app.terminate(); app.launch()
        let relaunched = try waitCameraReview(app, "confirmed-photo-persists-without-duplicate-Photos-submit") { $0.ready && $0.libraryIDs == [second] }
        XCTAssertEqual(relaunched.photoSaves, 0); XCTAssertEqual(relaunched.photoAuthorizations, 0)
        XCTAssertTrue(relaunched.awaitingIDs.isEmpty)
        app.buttons["library-photo-" + second].tap()
        let reopened = try waitCameraReview(app, "confirmed-edit-restores-after-relaunch") {
            $0.selectedID == second && $0.previewReady && $0.filmStock == "ilford_hp5_plus_400"
        }
        XCTAssertEqual(reopened.committedCrop, [0.25, 0.25, 0.5, 0.5], "Persisted framing crop was lost on relaunch")
        expectLabel(app.staticTexts["film-selected-stock"], "Ilford HP5 Plus 400")
        app.buttons["camera-review-fixture-audit"].tap()
        try waitCameraReview(app, "relaunch-preserves-confirmed-original-bytes") { $0.auditVersion > 0 && $0.committedRawMatches == true && $0.fixtureIntact }
    }

    @MainActor
    func testCameraReviewCloseDeletesUnconfirmedOriginal() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraReviewExperiment("CLOSE")
        app.buttons["camera-review-fixture-stage"].tap()
        wait(app.buttons["camera-review-confirm"])
        let pending = try waitCameraReview(app, "close-case-RAW-awaits-confirmation") {
            $0.awaitingIDs.count == 1 && $0.stagedFileExists
        }
        let id = try XCTUnwrap(pending.lastCaptureID)
        assertUnconfirmed(pending, id: id)
        XCTAssertEqual(app.buttons["camera-close"].label, "删除这张原片并关闭")
        try assertRealReviewVisible(app, name: "camera-review-close-starts-from-unconfirmed-RAW")
        app.buttons["camera-close"].tap()
        let closed = try waitCameraReview(app, "close-deletes-the-unconfirmed-original") {
            !$0.showsCamera && $0.awaitingIDs.isEmpty && !$0.stagedFileExists
        }
        XCTAssertTrue(closed.photoIDs.isEmpty && closed.libraryIDs.isEmpty)
        XCTAssertEqual(closed.originalsCount, 0)
        XCTAssertEqual(closed.photoAuthorizations, 0); XCTAssertEqual(closed.photoSaves, 0)
        XCTAssertEqual(closed.handoffRequests, 0)
        XCTAssertFalse(app.buttons["library-capture-recovery"].exists, "The shooting-recovery entry must not exist")
        XCTAssertFalse(app.buttons["查看并确认"].exists, "An unconfirmed original must not be recoverable")
        app.buttons["camera-review-fixture-audit"].tap()
        try waitCameraReview(app, "close-deleted-the-only-copy") {
            $0.auditVersion > 0 && $0.retainedRawMatches == nil && $0.fixtureIntact
        }
        capture(app, "camera-review-close-deletes-unconfirmed-original")
    }

    @MainActor
    func testCameraUnconfirmedReviewIsDeletedOnRestart() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraReviewExperiment("RESTART")
        app.buttons["camera-review-fixture-stage"].tap()
        wait(app.buttons["camera-review-confirm"])
        let pending = try waitCameraReview(app, "restart-case-RAW-awaits-confirmation") { $0.awaitingIDs.count == 1 && $0.stagedFileExists }
        let id = try XCTUnwrap(pending.lastCaptureID)
        assertUnconfirmed(pending, id: id)
        try assertRealReviewVisible(app, name: "camera-review-unconfirmed-before-restart")
        app.terminate(); app.launch()
        let relaunched = try waitCameraReview(app, "restart-deletes-the-unconfirmed-original") {
            $0.ready && $0.awaitingIDs.isEmpty && !$0.stagedFileExists
        }
        XCTAssertTrue(relaunched.photoIDs.isEmpty && relaunched.libraryIDs.isEmpty)
        XCTAssertEqual(relaunched.originalsCount, 0)
        XCTAssertEqual(relaunched.photoAuthorizations, 0); XCTAssertEqual(relaunched.photoSaves, 0)
        XCTAssertEqual(relaunched.handoffRequests, 0)
        XCTAssertNil(relaunched.lastCaptureID)
        XCTAssertFalse(app.buttons["library-capture-recovery"].exists, "The shooting-recovery entry must not exist")
        XCTAssertFalse(app.buttons["查看并确认"].exists, "An unconfirmed original must not be recoverable")
        app.buttons["camera-review-fixture-audit"].tap()
        try waitCameraReview(app, "no-unconfirmed-original-survived-the-restart") {
            $0.auditVersion > 0 && $0.retainedRawMatches == nil && $0.fixtureIntact
        }
        capture(app, "camera-review-unconfirmed-deleted-on-restart")
    }

    private struct CameraControlsObservation: Decodable {
        struct CaptureSettings: Decodable, Equatable {
            let mode: String
            let shutterSeconds: Double
            let iso: Double
            let aperture: Double
            let automaticISO: Bool
            let automaticAperture: Bool
            let exposureBias: Double
            let whiteBalanceAuto: Bool
            let whiteBalanceSelection: String?
            let whiteBalanceTemperature: Double
            let whiteBalanceTint: Double
            let flash: String
            let rawFormat: String
            let photoDimensionsID: String?
        }
        struct LiveSettingsEvent: Decodable {
            let event: String
            let uptime: Double
            let editing: Bool
            let requestedVersion: UInt64
            let appliedVersion: UInt64
            let temperature: Double
            let tint: Double
            let iso: Double
            let shutter: Double
            let aperture: Double
            let exposureBias: Double
        }
        struct Zoom: Decodable {
            let id: String
            let displayFactor: Double
            let lensID: String
            let framingZoomFactor: Double
            let nativeZoomFactor: Double
            let title: String
        }
        let ready: Bool
        let closed: Bool
        let mode: String
        let whiteBalanceAuto: Bool
        let whiteBalanceSelection: String?
        let actualWhiteBalanceTemperature: Double?
        let actualWhiteBalanceTint: Double?
        let temperature: Double
        let tint: Double
        let aperture: Double
        let actualAperture: Double
        let automaticISO: Bool?
        let automaticAperture: Bool?
        let requestedISO: Double?
        let actualISO: Double?
        let requestedShutterSeconds: Double?
        let actualShutterSeconds: Double?
        let exposureBias: Double?
        let meteringOffset: Double?
        let exposurePolicy: [String: Bool]?
        let fixedISOSupport: [String: Bool]?
        let zoomOptions: [Zoom]?
        let selectedZoomID: String?
        let displayZoomFactor: Double?
        let nativeZoomFactor: Double?
        let framingZoomFactor: Double?
        let rawFormat: String
        let selectedDimensionsID: String
        let actualRAWDimensionsID: String?
        let resolutionOptions: [String]
        let settingsRequestVersion: UInt64?
        let settingsSubmittedVersion: UInt64?
        let settingsAppliedVersion: UInt64?
        let settingsCoalescedRequestCount: UInt64?
        let isApplyingSettings: Bool?
        let isApplyingNativeSettings: Bool?
        let appliedSettingsRevision: UInt64?
        let isUpdatingCaptureConfiguration: Bool?
        let isWaitingForExposureStability: Bool?
        let isCaptureInProgress: Bool?
        let isPreparingCapture: Bool?
        let capturePreparationMessage: String?
        let captureAttempts: Int?
        let capturePreparedCount: Int?
        let captureCancelledCount: Int?
        let frozenCaptureSettings: CaptureSettings?
        let preparedCaptureSettings: CaptureSettings?
        let frozenCaptureVersion: UInt64?
        let preparedCaptureVersion: UInt64?
        let controllerState: String?
        let startupInFlight: Bool?
        let startupCompletionCount: Int?
        let startupPreviewProbe: Bool?
        let liveSettingsInputCount: Int?
        let liveSettingsAudit: [LiveSettingsEvent]?
        let appliedRAWFormat: String?
        let appliedPhotoDimensionsID: String?
        let physicalOrientation: Int
        let layoutOrientation: Int?
        let gravityLandscape: Bool?
        let controlRotationAngle: Double?
        let interfaceOrientation: Int
        let windowFrame: [Double]?
        let windowSafeInsets: [Double]?
        let captureRotationAngle: Double
        let handoffRequests: Int
        let selectedLensID: String?
        let lensOptions: [String]?
        let error: String?
    }

    @MainActor
    private func cameraControlsState(_ app: XCUIApplication) throws -> CameraControlsObservation {
        let element = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
        let text = element.value as? String ?? "{}"
        return try JSONDecoder().decode(CameraControlsObservation.self, from: Data(text.utf8))
    }

    @MainActor
    @discardableResult
    private func waitCameraControls(_ app: XCUIApplication, _ label: String,
                                     matches: @escaping (CameraControlsObservation) -> Bool) throws -> CameraControlsObservation {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.cameraControlsState(app) else { return false }
            return matches(state)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed, label)
        let state = try cameraControlsState(app)
        print("FILMSIM_CAMERA_CONTROLS \(label) physical=\(state.physicalOrientation) interface=\(state.interfaceOrientation) mode=\(state.mode) wb=\(state.temperature),\(state.tint) aperture=\(state.aperture)/\(state.actualAperture) raw=\(state.rawFormat) size=\(state.selectedDimensionsID) actual=\(state.actualRAWDimensionsID ?? "none") handoffs=\(state.handoffRequests)")
        return state
    }

    @MainActor
    private func cameraControlsExperiment(settingsOverlap: Bool = false, liveSettingsAudit: Bool = false,
                                          captureReadiness: Bool = false) throws -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-camera-controls-experiment", "FilmSimCameraControlsExperiment-" + UUID().uuidString]
        if settingsOverlap { app.launchArguments.append("--filmsim-camera-settings-overlap") }
        if liveSettingsAudit { app.launchArguments.append("--filmsim-camera-live-settings-audit") }
        if captureReadiness { app.launchArguments.append("--filmsim-camera-capture-readiness") }
        app.launch()
        let state = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
        wait(state)
        try waitCameraControls(app, "simulated-controls-ready") { $0.ready }
        return app
    }

    @MainActor
    private func screenshotCropped(_ app: XCUIApplication, frame: CGRect) throws -> CGImage {
        guard let image = app.screenshot().image.cgImage else { throw NSError(domain: "ScreenshotCrop", code: 1) }
        let bounds = app.frame
        let sx = CGFloat(image.width)/bounds.width, sy = CGFloat(image.height)/bounds.height
        let crop = CGRect(x: (frame.minX-bounds.minX)*sx, y: (frame.minY-bounds.minY)*sy,
                          width: frame.width*sx, height: frame.height*sy).integral
        guard let result = image.cropping(to: crop) else { throw NSError(domain: "ScreenshotCrop", code: 2) }
        return result
    }

    @MainActor
    private func screenshotRGB(_ app: XCUIApplication, frame: CGRect) throws -> [Double] {
        let image = try screenshotCropped(app, frame: frame)
        var pixels = [UInt8](repeating: 0, count: image.width*image.height*4)
        let ok = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        XCTAssertTrue(ok)
        let count = image.width*image.height
        return (0..<3).map { channel in
            stride(from: channel, to: pixels.count, by: 4).reduce(0.0) { $0 + Double(pixels[$1])/255 }/Double(count)
        }
    }

    @MainActor
    private func assertWhiteBalanceSelection(_ app: XCUIApplication, id: String) {
        for candidate in ["camera-wb-auto", "camera-wb-preset-5500", "camera-wb-preset-6500", "camera-wb-preset-3200", "camera-wb-preset-4000", "camera-wb-manual"] {
            let button = app.buttons[candidate]
            XCTAssertTrue(button.exists, "WB symbol choice disappeared")
            XCTAssertEqual(button.isSelected, candidate == id, "WB selection highlight is not exclusive")
            XCTAssertEqual(button.value as? String, candidate == id ? "已选择" : "未选择")
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
        }
        let manual = id == "camera-wb-manual"
        XCTAssertEqual(app.sliders["camera-wb-temperature"].exists, manual)
        XCTAssertEqual(app.sliders["camera-wb-tint"].exists, manual)
    }

    @MainActor
    func testCameraStartupHidesStalePreviewUntilReadyAndCloseCancels() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        func launch() -> XCUIApplication {
            let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
            app.launchArguments = ["--filmsim-camera-controls-experiment",
                "FilmSimCameraControlsExperiment-" + UUID().uuidString, "--filmsim-camera-startup-readiness"]
            app.launch()
            return app
        }
        func edgePixels(_ app: XCUIApplication, frame: CGRect) throws -> [[Double]] {
            let image = try screenshotCropped(app, frame: frame)
            let positions: [(Double, Double)] = [(0.03, 0.03), (0.5, 0.03), (0.97, 0.03),
                (0.03, 0.5), (0.97, 0.5), (0.03, 0.97), (0.5, 0.97), (0.97, 0.97)]
            return try positions.map { x, y in
                let rect = CGRect(x: Double(image.width) * x - 3, y: Double(image.height) * y - 3, width: 6, height: 6).integral
                let sample = try XCTUnwrap(image.cropping(to: rect))
                var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
                let decoded = pixels.withUnsafeMutableBytes { storage -> Bool in
                    guard let context = CGContext(data: storage.baseAddress, width: 8, height: 8,
                        bitsPerComponent: 8, bytesPerRow: 8 * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                    context.draw(sample, in: CGRect(x: 0, y: 0, width: 8, height: 8))
                    return true
                }
                XCTAssertTrue(decoded)
                return (0..<3).map { channel in
                    stride(from: channel, to: pixels.count, by: 4).reduce(0.0) { $0 + Double(pixels[$1]) / 255 } / 64
                }
            }
        }
        func assertCovered(_ app: XCUIApplication) throws -> CGRect {
            let state = try waitCameraControls(app, "startup-awaiting-simulated-native-ready") {
                $0.controllerState == "configuring" && $0.startupInFlight == true
            }
            XCTAssertEqual(state.startupPreviewProbe, true)
            XCTAssertEqual(state.startupCompletionCount, 0)
            XCTAssertEqual(state.mode, "manual")
            XCTAssertEqual(state.requestedShutterSeconds, 0.125)
            XCTAssertEqual(state.requestedISO, 55)
            XCTAssertEqual(state.aperture, 4)
            let preview = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
            wait(preview)
            let frame = preview.frame
            let pixels = try edgePixels(app, frame: frame)
            print("FILMSIM_CAMERA_STARTUP_PIXELS configuring-covered frame=\(frame) RGB=\(pixels)")
            // The same bright green diagnostic lies below the production
            // cover in both arms. Removing only that cover must fail pixels.
            for rgb in pixels { XCTAssertLessThan(rgb.max() ?? 1, 0.04, "Configuring preview leaked stale bright pixels through its restoration cover") }
            let loading = app.descendants(matching: .any).matching(identifier: "camera-state-loading").firstMatch
            XCTAssertTrue(loading.exists, "Restoring preview has no accessible loading spinner")
            XCTAssertFalse(app.staticTexts["正在连接相机"].exists, "Restoring preview still shows connection wording")
            XCTAssertFalse(app.staticTexts["正在请求相机访问"].exists, "Loading has visible wording instead of only a spinner")
            let cover = app.descendants(matching: .any).matching(identifier: "camera-preview-restoring-cover").firstMatch
            XCTAssertTrue(cover.exists)
            XCTAssertEqual(cover.frame.minX, frame.minX, accuracy: 0.75)
            XCTAssertEqual(cover.frame.minY, frame.minY, accuracy: 0.75)
            XCTAssertEqual(cover.frame.width, frame.width, accuracy: 0.75)
            XCTAssertEqual(cover.frame.height, frame.height, accuracy: 0.75)
            XCTAssertFalse(app.buttons["camera-capture"].isEnabled)
            XCTAssertTrue(app.buttons["camera-close"].isEnabled)
            return frame
        }
        let first = launch()
        let frame = try assertCovered(first)
        capture(first, "camera-startup-configuring-opaque-cover")
        let ready = try waitCameraControls(first, "current-startup-ready-reveals-preview") {
            $0.ready && $0.startupInFlight == false && $0.startupCompletionCount == 1
        }
        XCTAssertEqual(ready.actualShutterSeconds, 0.125)
        XCTAssertEqual(ready.actualISO, 55)
        XCTAssertEqual(ready.actualAperture, 4)
        let visible = try edgePixels(first, frame: frame)
        print("FILMSIM_CAMERA_STARTUP_PIXELS ready-visible RGB=\(visible)")
        for rgb in visible {
            XCTAssertGreaterThan(rgb[1], 0.8, "Ready preview remained covered")
            XCTAssertLessThan(rgb[0], 0.05); XCTAssertLessThan(rgb[2], 0.05)
        }
        XCTAssertFalse(first.descendants(matching: .any).matching(identifier: "camera-preview-restoring-cover").firstMatch.exists)
        XCTAssertTrue(first.buttons["camera-capture"].isEnabled)
        capture(first, "camera-startup-ready-reveals-probe-and-enables-shutter")
        first.buttons["camera-close"].tap(); wait(first.staticTexts["camera-controls-closed"])
        first.terminate()

        let cancelled = launch()
        _ = try assertCovered(cancelled)
        cancelled.buttons["camera-close"].tap()
        wait(cancelled.staticTexts["camera-controls-closed"])
        try waitCameraControls(cancelled, "close-invalidates-startup-generation") {
            $0.closed && $0.controllerState == "idle" && $0.startupInFlight == false && $0.startupCompletionCount == 0
        }
        let lateReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = try? self.cameraControlsState(cancelled) else { return false }
            return value.controllerState == "running" || (value.startupCompletionCount ?? 0) > 0 || !value.closed
        }, object: nil)
        lateReady.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [lateReady], timeout: 12.5), .completed,
                       "A cancelled startup revealed or restarted the closed camera")
        let closed = try policyCheckpoint(cancelled, "startup-close-has-no-late-reveal")
        XCTAssertEqual(closed.handoffRequests, 0)
        capture(cancelled, "camera-startup-close-stays-closed-after-delayed-ready")
    }

    @MainActor
    func testCameraLongSliderDragSubmitsBeforeFingerRelease() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment(liveSettingsAudit: true)
        app.buttons["camera-parameter-whiteBalance"].tap()
        let manual = app.buttons["camera-wb-manual"]
        wait(manual); manual.tap()
        wait(app.sliders["camera-wb-temperature"])
        try waitCameraControls(app, "live-drag-manual-wb-preserved") {
            $0.whiteBalanceSelection == "manual" && $0.settingsRequestVersion == $0.settingsAppliedVersion && $0.isApplyingSettings == false
        }
        app.buttons["camera-parameter-close"].tap()
        app.buttons["camera-parameter-exposure"].tap()
        let slider = app.sliders["camera-ev-slider"]
        wait(slider)
        let initial = try waitCameraControls(app, "live-drag-initial-acknowledged") {
            $0.whiteBalanceSelection == "manual" && $0.settingsRequestVersion == $0.settingsAppliedVersion && $0.isApplyingSettings == false
        }
        let destination = 1.75
        thumb(slider, value: try XCTUnwrap(initial.exposureBias), range: -2...2)
            .press(forDuration: 0.08, thenDragTo: thumb(slider, value: destination, range: -2...2),
                   withVelocity: XCUIGestureVelocity(rawValue: 60), thenHoldForDuration: 0)
        let final = try waitCameraControls(app, "long-drag-final-value-drained") {
            ($0.exposureBias ?? 0) > (initial.exposureBias ?? 0)+0.9 && $0.settingsRequestVersion == $0.settingsAppliedVersion &&
                $0.isApplyingSettings == false && $0.liveSettingsAudit?.contains { $0.event == "end" } == true
        }
        let audit = try XCTUnwrap(final.liveSettingsAudit)
        let begin = try XCTUnwrap(audit.first { $0.event == "begin" })
        let end = try XCTUnwrap(audit.last { $0.event == "end" })
        let submitted = audit.filter { $0.event == "submitted" && $0.editing }
        let applied = audit.filter { $0.event == "applied" && $0.editing }
        print("FILMSIM_CAMERA_LIVE_DRAG inputs=\(final.liveSettingsInputCount ?? 0) begin=\(begin.uptime) end=\(end.uptime) audit=\(String(describing: app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch.value))")
        XCTAssertGreaterThanOrEqual(final.liveSettingsInputCount ?? 0, 8, "Gesture produced too few actual binding updates")
        XCTAssertGreaterThanOrEqual(submitted.count, 4, "Latest settings did not advance while the finger was still down; trailing debounce remains")
        XCTAssertGreaterThanOrEqual(applied.count, 2, "Only slider labels changed; no backend acknowledgement occurred during the drag")
        let first = try XCTUnwrap(submitted.first), last = try XCTUnwrap(submitted.last)
        // The native slider reports its first value when the drag starts,
        // after the gesture's 0.08 s hold; the earlier SwiftUI control also
        // jumped a few hundredths on touch-down. Keep the bound about prompt
        // movement rather than a touch-down artefact, with headroom for the
        // hold and Simulator scheduling.
        XCTAssertLessThan(first.uptime-begin.uptime, 0.22, "First changed draft was delayed")
        XCTAssertGreaterThan(last.uptime-first.uptime, 0.3, "Submissions were a final burst rather than continuous updates")
        XCTAssertLessThan(last.uptime, end.uptime, "Last audited in-drag submission was after release")
        XCTAssertGreaterThan(last.requestedVersion, first.requestedVersion)
        XCTAssertGreaterThan(last.exposureBias-first.exposureBias, 0.7, "Repeated versions did not carry progressively changed EV values")
        for (previous, next) in zip(submitted, submitted.dropFirst()) {
            XCTAssertGreaterThanOrEqual(next.uptime-previous.uptime, 0.029, "Camera UI exceeded its approximately thirty-Hz submission budget")
        }
        let lastSubmitted = try XCTUnwrap(audit.last { $0.event == "submitted" })
        XCTAssertEqual(lastSubmitted.exposureBias, try XCTUnwrap(final.exposureBias), accuracy: 0.001, "Release failed to publish the final EV thumb value")
        for event in submitted {
            XCTAssertEqual(event.temperature, initial.temperature, accuracy: 0.5, "Exposure drag reset manual WB temperature in a submitted snapshot")
            XCTAssertEqual(event.tint, initial.tint, accuracy: 0.01, "Exposure drag reset manual WB tint in a submitted snapshot")
            XCTAssertEqual(event.iso, try XCTUnwrap(initial.requestedISO), accuracy: 0.01)
            XCTAssertEqual(event.shutter, try XCTUnwrap(initial.requestedShutterSeconds), accuracy: 0.000001)
            XCTAssertEqual(event.aperture, initial.aperture, accuracy: 0.0001)
        }
        XCTAssertEqual(final.temperature, initial.temperature, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(final.actualWhiteBalanceTemperature), final.temperature, accuracy: 0.5)
        XCTAssertEqual(final.tint, initial.tint, accuracy: 0.01)
        XCTAssertEqual(final.mode, initial.mode)
        XCTAssertEqual(final.requestedISO, initial.requestedISO)
        XCTAssertEqual(final.requestedShutterSeconds, initial.requestedShutterSeconds)
        XCTAssertEqual(final.handoffRequests, 0)
        XCTAssertEqual(final.isCaptureInProgress, false)
        capture(app, "camera-live-exposure-drag-final-acknowledged")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    /// The camera's EV rail is the editor's resettable slider: double-tapping
    /// its knob returns exposure compensation to 0 EV in every mode that
    /// offers the editable control (AUTO, A and S). M and the fully fixed S
    /// tuple show the read-only meter instead, so there is no knob to reset.
    /// The knob-only hit area is pinned by SliderResetRegression; this drives
    /// the real camera binding and waits for the edit transaction to apply.
    @MainActor
    func testCameraEVKnobDoubleTapResetsToZeroInAdjustableModes() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment(liveSettingsAudit: true)
        for mode in ["auto", "aperturePriority", "shutterPriority"] {
            if mode != "auto" { try selectCameraMode(app, mode) }
            // The card toggles, so only tap the parameter when neither its
            // editable slider nor its read-only meter is on screen.
            let meter = app.descendants(matching: .any).matching(identifier: "camera-ev-meter").firstMatch
            if !app.sliders["camera-ev-slider"].exists && !meter.exists {
                app.buttons["camera-parameter-exposure"].tap()
            }
            let slider = app.sliders["camera-ev-slider"]
            wait(slider)
            try waitCameraControls(app, "EV-reset-fixture-" + mode) {
                $0.mode == mode && $0.exposurePolicy?["canAdjustExposureBias"] == true
                    && $0.settingsRequestVersion == $0.settingsAppliedVersion && $0.isApplyingSettings == false
            }
            slider.adjust(toNormalizedSliderPosition: 0.78)
            let raised = try waitCameraControls(app, "EV-reset-raised-" + mode) {
                ($0.exposureBias ?? 0) > 0.3 && $0.settingsRequestVersion == $0.settingsAppliedVersion
                    && $0.isApplyingSettings == false
            }
            let knob = thumb(slider, value: Double(try XCTUnwrap(raised.exposureBias)), range: -2...2)
            knob.doubleTap()
            let reset = try waitCameraControls(app, "EV-reset-done-" + mode) {
                abs($0.exposureBias ?? 1) < 0.001 && $0.settingsRequestVersion == $0.settingsAppliedVersion
                    && $0.isApplyingSettings == false && $0.liveSettingsAudit?.contains { $0.event == "end" } == true
            }
            XCTAssertEqual(try XCTUnwrap(reset.exposureBias), 0, accuracy: 0.001,
                           mode + " knob double tap did not restore 0 EV")
            XCTAssertEqual(reset.exposurePolicy?["canAdjustExposureBias"], true,
                           mode + " changed exposure mode after the EV reset")
            capture(app, "camera-ev-double-tap-reset-" + mode)
            // Close the card before the next mode; its button toggles.
            app.buttons["camera-parameter-exposure"].tap()
        }
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    private func cameraManualReadinessExperiment(preserveFixedShutter: Bool = false) throws -> XCUIApplication {
        let app = try cameraControlsExperiment(captureReadiness: true)
        var fixedShutter: Double?
        if preserveFixedShutter {
            try selectCameraMode(app, "shutterPriority")
            app.buttons["camera-parameter-shutter"].tap()
            let slider = app.sliders["camera-shutter-slider"]
            wait(slider); slider.adjust(toNormalizedSliderPosition: 0.78)
            let limited = try waitCameraControls(app, "S-requested-long-shutter-differs-from-preview-readback") {
                ($0.requestedShutterSeconds ?? 0) > 0.1 && ($0.actualShutterSeconds ?? 1) < 0.07 &&
                    $0.settingsRequestVersion == $0.settingsAppliedVersion && $0.isApplyingNativeSettings == false && $0.isApplyingSettings == false
            }
            fixedShutter = limited.requestedShutterSeconds
        }
        try selectCameraMode(app, "manual")
        let manual = try waitCameraControls(app, "readiness-fixture-M-native-ready") {
            $0.mode == "manual" && $0.settingsRequestVersion == $0.settingsSubmittedVersion &&
                $0.settingsRequestVersion == $0.settingsAppliedVersion && $0.isApplyingNativeSettings == false && $0.isApplyingSettings == false
        }
        if let fixedShutter {
            XCTAssertEqual(try XCTUnwrap(manual.requestedShutterSeconds), fixedShutter, accuracy: 0.000001,
                           "S to M replaced a user-fixed shutter with capped preview exposure")
        }
        return app
    }

    @MainActor
    func testCameraShutterAcceptsPendingSettingsAndFreezesLatestDraft() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraManualReadinessExperiment(preserveFixedShutter: true)
        let initial = try cameraControlsState(app)
        app.buttons["camera-parameter-iso"].tap()
        let iso = app.sliders["camera-iso-slider"]
        wait(iso); iso.adjust(toNormalizedSliderPosition: 0.73)
        let pending = try policyCheckpoint(app, "shutter-pending-latest-ISO-draft")
        XCTAssertGreaterThan(try XCTUnwrap(pending.requestedISO), try XCTUnwrap(initial.requestedISO)+20)
        XCTAssertEqual(pending.isApplyingSettings, true,
                       "Injected queue acceptance was not in flight; this cannot verify the old shutter gray-lock regression")
        XCTAssertGreaterThan(try XCTUnwrap(pending.settingsRequestVersion), try XCTUnwrap(pending.settingsAppliedVersion))
        let shutter = app.buttons["camera-capture"]
        XCTAssertTrue(shutter.isEnabled, "Ordinary parameter application still disables the shutter")
        shutter.tap()
        let frozen = try waitCameraControls(app, "shutter-freezes-before-first-await") {
            $0.captureAttempts == 1 && $0.isCaptureInProgress == true
        }
        let requested = try XCTUnwrap(frozen.frozenCaptureSettings)
        XCTAssertEqual(requested.mode, "manual")
        XCTAssertEqual(requested.iso, try XCTUnwrap(pending.requestedISO), accuracy: 0.001)
        XCTAssertEqual(requested.shutterSeconds, try XCTUnwrap(pending.requestedShutterSeconds), accuracy: 0.000001)
        XCTAssertEqual(requested.aperture, pending.aperture, accuracy: 0.0001)
        XCTAssertEqual(requested.whiteBalanceTemperature, pending.temperature, accuracy: 0.1)
        XCTAssertEqual(requested.whiteBalanceTint, pending.tint, accuracy: 0.01)
        XCTAssertEqual(requested.rawFormat, pending.rawFormat)
        XCTAssertEqual(requested.photoDimensionsID, pending.selectedDimensionsID)
        XCTAssertEqual(frozen.frozenCaptureVersion, pending.settingsRequestVersion)
        XCTAssertFalse(shutter.isEnabled, "A second shutter request can enter while the first is preparing")
        XCTAssertTrue(app.buttons["camera-close"].isEnabled, "Pre-submission preparation blocks Close")
        XCTAssertFalse(app.staticTexts["正在等待曝光稳定"].exists, "M is still described as waiting for automatic exposure convergence")
        capture(app, "camera-shutter-pending-settings-prepares-frozen-M-draft")
        let prepared = try waitCameraControls(app, "only-frozen-latest-draft-reaches-readiness-boundary") {
            $0.capturePreparedCount == 1 && $0.isCaptureInProgress == false
        }
        XCTAssertEqual(prepared.preparedCaptureSettings, requested)
        XCTAssertEqual(prepared.preparedCaptureVersion, frozen.frozenCaptureVersion)
        XCTAssertEqual(prepared.settingsAppliedVersion, frozen.frozenCaptureVersion)
        XCTAssertEqual(prepared.captureCancelledCount, 0)
        XCTAssertEqual(prepared.handoffRequests, 0, "Readiness-only diagnostic created a photograph")
        XCTAssertTrue(shutter.isEnabled)
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraPendingCaptureCancelsOnNewDraftAndClose() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraManualReadinessExperiment()
        app.buttons["camera-parameter-iso"].tap()
        let iso = app.sliders["camera-iso-slider"]
        wait(iso); iso.adjust(toNormalizedSliderPosition: 0.64)
        XCTAssertTrue(app.buttons["camera-capture"].isEnabled)
        app.buttons["camera-capture"].tap()
        let first = try waitCameraControls(app, "first-pending-shutter-is-reserved") {
            $0.captureAttempts == 1 && $0.isCaptureInProgress == true
        }
        app.buttons["camera-parameter-shutter"].tap()
        let duration = app.sliders["camera-shutter-slider"]
        wait(duration); duration.adjust(toNormalizedSliderPosition: 0.9)
        let changed = try waitCameraControls(app, "new-duration-cancels-old-frozen-shutter") {
            $0.captureCancelledCount == 1 && $0.isCaptureInProgress == false
        }
        XCTAssertEqual(changed.capturePreparedCount, 0, "Obsolete frozen draft reached the readiness boundary")
        XCTAssertNotEqual(changed.requestedShutterSeconds, first.frozenCaptureSettings?.shutterSeconds)
        XCTAssertEqual(changed.mode, "manual")
        XCTAssertTrue(app.buttons["camera-capture"].isEnabled)
        app.buttons["camera-capture"].tap()
        let second = try waitCameraControls(app, "retry-reserves-only-newer-draft") {
            $0.captureAttempts == 2 && $0.isCaptureInProgress == true
        }
        XCTAssertEqual(second.frozenCaptureSettings?.shutterSeconds, changed.requestedShutterSeconds)
        XCTAssertGreaterThan(try XCTUnwrap(second.frozenCaptureVersion), try XCTUnwrap(first.frozenCaptureVersion))
        XCTAssertTrue(app.buttons["camera-close"].isEnabled)
        capture(app, "camera-preparation-allows-close-without-late-capture")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
        try waitCameraControls(app, "close-cancels-reservation-and-stops-controller") {
            $0.closed && $0.controllerState == "idle" && $0.isCaptureInProgress == false && $0.captureCancelledCount == 2
        }
        let unexpected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = try? self.cameraControlsState(app) else { return false }
            return (value.capturePreparedCount ?? 0) > 0 || value.controllerState == "running" || value.handoffRequests > 0
        }, object: nil)
        unexpected.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [unexpected], timeout: 3.2), .completed,
                       "A late native response captured or restarted the closed camera")
        let closed = try policyCheckpoint(app, "closed-camera-has-no-late-readiness-or-handoff")
        XCTAssertEqual(closed.capturePreparedCount, 0)
        XCTAssertEqual(closed.handoffRequests, 0)
    }

    @MainActor
    func testCameraExposureModesUseOneCapabilityFilteredRow() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        func assertRow(_ names: [String], selected: String, physical: UIDeviceOrientation = .portrait) {
            let buttons = names.map { app.buttons["camera-mode-" + $0] }
            for (name, button) in zip(names, buttons) {
                XCTAssertTrue(button.exists)
                XCTAssertGreaterThanOrEqual(button.frame.width, 43.5)
                XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
                XCTAssertEqual(cameraLogicalFrame(button.frame, physical: physical).midY, cameraLogicalFrame(buttons[0].frame, physical: physical).midY, accuracy: 2, "Exposure modes still use multiple rows")
                XCTAssertEqual(button.isSelected, name == selected)
                XCTAssertEqual(button.value as? String, name == selected ? "已选择" : "可用")
                XCTAssertTrue(app.frame.insetBy(dx: -0.75, dy: -0.75).contains(button.frame), "Exposure option escaped the visible screen")
                if let state = try? cameraControlsState(app), let window = state.windowFrame, let inset = state.windowSafeInsets,
                   window.count == 4, inset.count == 4, window[2] > 0 {
                    let safe = CGRect(x: window[0]+inset[1], y: window[1]+inset[0], width: window[2]-inset[1]-inset[3], height: window[3]-inset[0]-inset[2])
                    XCTAssertTrue(safe.insetBy(dx: -0.75, dy: -0.75).contains(button.frame), "Exposure option enters the notch or home safe area")
                }
            }
        }
        app.buttons["camera-mode-picker"].tap()
        assertRow(["auto", "aperturePriority", "shutterPriority", "manual"], selected: "auto")
        capture(app, "camera-mode-row-wide-four-options")
        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            try waitCameraControls(app, "mode-row-variable-landscape-\(physical.rawValue)") { $0.layoutOrientation == physical.rawValue }
            assertRow(["auto", "aperturePriority", "shutterPriority", "manual"], selected: "auto", physical: physical)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            capture(app, "camera-mode-row-wide-landscape-\(physical.rawValue)")
        }
        XCUIDevice.shared.orientation = .portrait
        try waitCameraControls(app, "mode-row-variable-back-to-portrait") { $0.layoutOrientation == 1 }
        app.buttons["camera-mode-aperturePriority"].coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.15)).tap()
        try waitCameraControls(app, "mode-row-selects-A-on-variable-aperture") { $0.mode == "aperturePriority" }
        app.buttons["camera-mode-picker"].tap()
        assertRow(["auto", "aperturePriority", "shutterPriority", "manual"], selected: "aperturePriority")
        app.buttons["camera-parameter-close"].tap()
        app.buttons["camera-parameter-iso"].tap()
        let isoAuto = app.buttons["camera-iso-auto"], isoFixed = app.buttons["camera-iso-fixed"]
        for button in [isoAuto, isoFixed] {
            wait(button)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5, "ISO segment lost its full hit width under plain style")
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5, "ISO segment lost its 44pt hit height under plain style")
        }
        isoFixed.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.15)).tap()
        try waitCameraControls(app, "mode-row-A-ISO-fixed-hit-region") { $0.mode == "aperturePriority" && $0.automaticISO == false }
        isoAuto.tap()
        try waitCameraControls(app, "mode-row-A-ISO-auto-restored") { $0.mode == "aperturePriority" && $0.automaticISO == true }
        app.buttons["camera-parameter-close"].tap()
        let half = try XCTUnwrap(try cameraControlsState(app).zoomOptions?.first { abs($0.displayFactor-0.5) < 0.01 })
        app.buttons["camera-lens-picker"].tap(); app.buttons["camera-zoom-" + half.id].tap()
        try waitCameraControls(app, "mode-row-fixed-lens-enters-AUTO") { $0.mode == "auto" && $0.selectedZoomID == half.id }
        app.buttons["camera-mode-picker"].tap()
        XCTAssertFalse(app.buttons["camera-mode-aperturePriority"].exists, "Fixed-aperture lens still shows A")
        assertRow(["auto", "shutterPriority", "manual"], selected: "auto")
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        capture(app, "camera-mode-row-fixed-three-options-no-A")
        XCUIDevice.shared.orientation = .landscapeLeft
        try waitCameraControls(app, "mode-row-fixed-landscape") { $0.layoutOrientation == UIDeviceOrientation.landscapeLeft.rawValue }
        XCTAssertFalse(app.buttons["camera-mode-aperturePriority"].exists)
        assertRow(["auto", "shutterPriority", "manual"], selected: "auto", physical: .landscapeLeft)
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        capture(app, "camera-mode-row-fixed-landscape-no-A")
        app.buttons["camera-close"].tap(); wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraWhiteBalanceIconsInheritActualAndPresetValues() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        app.buttons["camera-parameter-whiteBalance"].tap()
        let manual = app.buttons["camera-wb-manual"]
        guard manual.exists else {
            // Previous UI had only an auto switch and retained stale request
            // values instead of the frozen regression live-reading pair.
            let automatic = app.switches["camera-wb-auto"]
            wait(automatic)
            if automatic.value as? String == "1" { automatic.tap() }
            let old = try cameraControlsState(app)
            print("FILMSIM_WB_OLD_MANUAL temperature=\(old.temperature) tint=\(old.tint)")
            capture(app, "camera-WB-before-stale-manual-inheritance")
            XCTAssertEqual(old.temperature, 4_875, accuracy: 0.1, "Auto→manual failed to inherit live measured temperature")
            XCTAssertEqual(old.tint, -7.5, accuracy: 0.1, "Auto→manual failed to inherit live measured tint")
            app.buttons["camera-close"].tap(); return
        }
        continueAfterFailure = false
        let initial = try cameraControlsState(app)
        XCTAssertEqual(initial.actualWhiteBalanceTemperature ?? .nan, 4_875, accuracy: 0.1)
        XCTAssertEqual(initial.actualWhiteBalanceTint ?? .nan, -7.5, accuracy: 0.1)
        assertWhiteBalanceSelection(app, id: "camera-wb-auto")
        manual.tap()
        try waitCameraControls(app, "WB-auto-to-M-inherits-live-pair") {
            $0.whiteBalanceSelection == "manual" && abs($0.temperature-4_875) < 0.1 && abs($0.tint+7.5) < 0.1
        }
        assertWhiteBalanceSelection(app, id: "camera-wb-manual")
        capture(app, "camera-WB-icon-row-and-live-manual-inheritance")
        let presets: [(String, String, Double, Double)] = [
            ("daylight", "5500", 5_500, 0), ("cloudy", "6500", 6_500, 0),
            ("tungsten", "3200", 3_200, 0), ("fluorescent", "4000", 4_000, 10)
        ]
        for (selection, suffix, temperature, tint) in presets {
            let id = "camera-wb-preset-" + suffix
            app.buttons[id].tap()
            try waitCameraControls(app, "WB-preset-" + selection) {
                $0.whiteBalanceSelection == selection && abs($0.temperature-temperature) < 0.1 && abs($0.tint-tint) < 0.1
            }
            assertWhiteBalanceSelection(app, id: id)
            manual.tap()
            try waitCameraControls(app, "WB-" + selection + "-to-M-preserves-pair") {
                $0.whiteBalanceSelection == "manual" && abs($0.temperature-temperature) < 0.1 && abs($0.tint-tint) < 0.1
            }
            assertWhiteBalanceSelection(app, id: "camera-wb-manual")
        }
        app.sliders["camera-wb-temperature"].adjust(toNormalizedSliderPosition: 0.81)
        app.sliders["camera-wb-tint"].adjust(toNormalizedSliderPosition: 0.74)
        try waitCameraControls(app, "WB-manual-pair-actually-adjusted") { $0.temperature > 7_000 && $0.tint > 30 }
        app.buttons["camera-wb-auto"].tap()
        try waitCameraControls(app, "WB-manual-back-to-auto") {
            $0.whiteBalanceSelection == "auto" && $0.actualWhiteBalanceTemperature == 4_875 && $0.actualWhiteBalanceTint == -7.5
        }
        assertWhiteBalanceSelection(app, id: "camera-wb-auto")
        manual.tap()
        let final = try waitCameraControls(app, "WB-auto-back-to-M-uses-new-live-pair") {
            $0.whiteBalanceSelection == "manual" && abs($0.temperature-4_875) < 0.1 && abs($0.tint+7.5) < 0.1
        }
        XCTAssertEqual(final.mode, "auto", "WB's M choice changed the independent exposure mode")
        capture(app, "camera-WB-manual-auto-manual-live-readback")
        app.buttons["camera-close"].tap(); wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraAChangesFixedLensWithExplicitAutoFallback() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        try selectCameraMode(app, "aperturePriority")
        let options = try XCTUnwrap(try cameraControlsState(app).zoomOptions)
        let half = try XCTUnwrap(options.first { abs($0.displayFactor-0.5) < 0.01 })
        app.buttons["camera-lens-picker"].tap()
        let target = app.buttons["camera-zoom-" + half.id]
        wait(target); target.tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let after = try cameraControlsState(app)
        print("FILMSIM_A_FIXED_LENS mode=\(after.mode) selected=\(after.selectedZoomID ?? "nil") lens=\(after.selectedLensID ?? "nil")")
        XCTAssertEqual(after.mode, "auto", "A→fixed lens must enter the advertised AUTO fallback")
        XCTAssertEqual(after.selectedZoomID, half.id, "Fixed lens selection was rejected")
        XCTAssertEqual(after.selectedLensID, half.lensID)
        capture(app, "camera-A-to-fixed-lens-AUTO-fallback")
        app.buttons["camera-close"].tap(); wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraDeviceZoomRailSelectsDirectlyAndKeepsReadback() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        app.buttons["camera-lens-picker"].tap()
        let initial = try cameraControlsState(app)
        guard let options = initial.zoomOptions else {
            // The installed previous UI has only a vertical physical-lens
            // list, with no direct framing presets. Measure that old surface.
            let old = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera-lens-controls-")).allElementsBoundByIndex
            XCTAssertGreaterThanOrEqual(old.count, 3, "Device-compatible 0.5×/1×/2× framing presets are missing")
            if let first = old.first {
                for button in old { XCTAssertEqual(button.frame.midY, first.frame.midY, accuracy: 2, "Zoom choices remain a vertical lens menu instead of a quick horizontal rail") }
            }
            capture(app, "camera-zoom-before-vertical-lens-menu")
            app.buttons["camera-close"].tap(); return
        }
        continueAfterFailure = false
        XCTAssertEqual(options.map(\.displayFactor).sorted(), [0.5, 1, 2], "The explicit simulated device profile changed")
        XCTAssertFalse(options.contains { abs($0.displayFactor-0.9) < 0.01 }, "Nonstandard 0.9× alias remains visible")
        let buttons = options.map { app.buttons["camera-zoom-" + $0.id] }
        for button in buttons {
            wait(button); XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5); XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
            XCTAssertEqual(button.frame.midY, buttons[0].frame.midY, accuracy: 2)
        }
        let shown = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "camera-zoom-")).allElementsBoundByIndex.map(\.identifier)
        XCTAssertEqual(Set(shown), Set(options.map { "camera-zoom-" + $0.id }), "Rail invented unsupported zoom choices")
        for factor in [2.0, 0.5, 1.0] {
            let option = try XCTUnwrap(options.first { abs($0.displayFactor-factor) < 0.01 })
            app.buttons["camera-zoom-" + option.id].tap()
            let state = try waitCameraControls(app, "direct-zoom-\(factor)-readback") {
                $0.selectedZoomID == option.id && abs(($0.displayZoomFactor ?? -1)-factor) < 0.01
                    && abs(($0.nativeZoomFactor ?? -1)-option.nativeZoomFactor) < 0.01
                    && abs(($0.framingZoomFactor ?? -1)-option.framingZoomFactor) < 0.01
            }
            XCTAssertEqual(state.mode, "auto"); XCTAssertEqual(state.selectedLensID, option.lensID)
            for button in buttons { XCTAssertTrue(button.exists && button.isHittable, "Zoom rail collapsed after a direct selection") }
        }
        capture(app, "camera-device-adaptive-zoom-rail-readback")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    private func selectCameraMode(_ app: XCUIApplication, _ mode: String) throws {
        app.buttons["camera-mode-picker"].tap()
        let choice = app.buttons["camera-mode-" + mode]
        wait(choice); choice.tap()
        try waitCameraControls(app, "explicit-mode-" + mode) { $0.mode == mode }
    }

    @MainActor
    private func policyCheckpoint(_ app: XCUIApplication, _ label: String) throws -> CameraControlsObservation {
        let state = try cameraControlsState(app)
        let marker = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
        print("FILMSIM_CAMERA_POLICY \(label) " + (marker.value as? String ?? "{}"))
        XCTAssertNotNil(state.exposurePolicy, "Controller policy is absent from the diagnostic boundary")
        XCTAssertNil(state.error)
        return state
    }

    @MainActor
    func testCameraAutoAndManualExposureStayExplicit() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let automatic = try policyCheckpoint(app, "AUTO-initial-policy")
        for key in ["canAdjustShutter", "canAdjustAperture", "canAdjustISO"] { XCTAssertEqual(automatic.exposurePolicy?[key], false) }
        for key in ["automaticShutter", "automaticAperture", "automaticISO"] { XCTAssertEqual(automatic.exposurePolicy?[key], true) }
        app.buttons["camera-parameter-iso"].tap()
        XCTAssertFalse(app.sliders["camera-iso-slider"].exists)
        XCTAssertFalse(app.buttons["手动"].exists, "AUTO ISO offers an implicit mode switch")
        app.buttons["camera-parameter-aperture"].tap()
        XCTAssertFalse(app.sliders["camera-aperture-slider"].exists, "AUTO exposes manual aperture")
        XCTAssertEqual(try cameraControlsState(app).mode, "auto")
        app.buttons["camera-parameter-exposure"].tap()
        let ev = app.sliders["camera-ev-slider"]
        wait(ev); ev.adjust(toNormalizedSliderPosition: 0.75)
        try waitCameraControls(app, "AUTO-EV-gesture-preserves-mode") { $0.mode == "auto" && ($0.exposureBias ?? 0) > 0.3 }
        try selectCameraMode(app, "manual")
        let manual = try policyCheckpoint(app, "M-fixed-exposure-policy")
        for key in ["automaticShutter", "automaticAperture", "automaticISO", "canAdjustExposureBias"] { XCTAssertEqual(manual.exposurePolicy?[key], false) }
        XCTAssertEqual(manual.exposureBias ?? .nan, 0, accuracy: 0.01)
        app.buttons["camera-parameter-iso"].tap()
        let iso = app.sliders["camera-iso-slider"]
        wait(iso)
        let unavailableAuto = app.buttons["camera-iso-auto"]
        XCTAssertFalse(unavailableAuto.exists && unavailableAuto.isEnabled, "M must remain fixed ISO")
        let before = try XCTUnwrap(manual.requestedISO)
        iso.adjust(toNormalizedSliderPosition: 0.72)
        try waitCameraControls(app, "M-real-ISO-gesture-readback") {
            $0.mode == "manual" && abs(($0.requestedISO ?? before)-before) > 20
                && abs(($0.actualISO ?? -1)-($0.requestedISO ?? -100)) < 1
        }
        app.buttons["camera-parameter-exposure"].tap()
        XCTAssertFalse(app.sliders["camera-ev-slider"].exists, "M presents editable compensation instead of metering")
        wait(app.descendants(matching: .any).matching(identifier: "camera-ev-meter").firstMatch)
        XCTAssertEqual(try cameraControlsState(app).mode, "manual")
        capture(app, "camera-M-readonly-meter-and-manual-ISO")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraAAndSPriorityPoliciesPreserveModeAndReadback() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        try selectCameraMode(app, "aperturePriority")
        let a = try policyCheckpoint(app, "A-policy")
        XCTAssertEqual(a.fixedISOSupport?["A-native"], false, "Fixture must exercise the missing native fixed-ISO tuple")
        XCTAssertEqual(a.fixedISOSupport?["A-metered-shutter"], true)
        XCTAssertEqual(a.exposurePolicy?["automaticShutter"], true)
        XCTAssertEqual(a.exposurePolicy?["canAdjustShutter"], false)
        XCTAssertEqual(a.exposurePolicy?["canAdjustAperture"], true)
        app.buttons["camera-parameter-aperture"].tap()
        let aperture = app.sliders["camera-aperture-slider"]
        wait(aperture); aperture.adjust(toNormalizedSliderPosition: 0.61)
        try waitCameraControls(app, "A-aperture-real-gesture-readback") {
            $0.mode == "aperturePriority" && abs($0.aperture-a.aperture) > 0.15 && abs($0.actualAperture-$0.aperture) < 0.03
        }
        app.buttons["camera-parameter-iso"].tap()
        let isoAuto = app.buttons["camera-iso-auto"], isoFixed = app.buttons["camera-iso-fixed"]
        wait(isoFixed); XCTAssertTrue(isoFixed.isEnabled); isoFixed.tap()
        try waitCameraControls(app, "A-fixed-ISO-remains-A") { $0.mode == "aperturePriority" && $0.automaticISO == false }
        let iso = app.sliders["camera-iso-slider"]
        wait(iso); iso.adjust(toNormalizedSliderPosition: 0.68)
        try waitCameraControls(app, "A-fixed-ISO-real-readback") {
            $0.mode == "aperturePriority" && ($0.requestedISO ?? 0) > 200 && abs(($0.actualISO ?? -1)-($0.requestedISO ?? -100)) < 1
        }
        isoAuto.tap()
        try waitCameraControls(app, "A-auto-ISO-restored") { $0.mode == "aperturePriority" && $0.automaticISO == true }
        app.buttons["camera-parameter-exposure"].tap()
        let ev = app.sliders["camera-ev-slider"]
        wait(ev); ev.adjust(toNormalizedSliderPosition: 0.75)
        try waitCameraControls(app, "A-EV-real-gesture") { $0.mode == "aperturePriority" && ($0.exposureBias ?? 0) > 0.3 }
        try selectCameraMode(app, "shutterPriority")
        let s = try policyCheckpoint(app, "S-policy")
        XCTAssertEqual(s.fixedISOSupport?["S-native"], false, "Fixture must exercise S's metered-aperture fallback")
        XCTAssertEqual(s.fixedISOSupport?["S-metered-aperture"], true)
        XCTAssertEqual(s.exposurePolicy?["canAdjustShutter"], true)
        app.buttons["camera-parameter-shutter"].tap()
        let shutter = app.sliders["camera-shutter-slider"]
        wait(shutter); shutter.adjust(toNormalizedSliderPosition: 0.72)
        try waitCameraControls(app, "S-shutter-real-gesture-readback") {
            $0.mode == "shutterPriority" && abs(($0.requestedShutterSeconds ?? 0)-($0.actualShutterSeconds ?? 1)) < 0.0001
                && abs(($0.requestedShutterSeconds ?? 0)-(s.requestedShutterSeconds ?? 0)) > 0.01
        }
        app.buttons["camera-parameter-iso"].tap()
        wait(isoFixed)
        XCTAssertTrue(isoFixed.isEnabled, "S fixed ISO is still disabled when native fixed-ISO support is absent")
        isoFixed.tap()
        try waitCameraControls(app, "S-fixed-ISO-without-native-tuple") { $0.mode == "shutterPriority" && $0.automaticISO == false }
        wait(iso)
        let beforeSISO = try XCTUnwrap(try cameraControlsState(app).requestedISO)
        iso.adjust(toNormalizedSliderPosition: 0.46)
        try waitCameraControls(app, "S-fixed-ISO-real-readback") {
            $0.mode == "shutterPriority" && abs(($0.requestedISO ?? beforeSISO)-beforeSISO) > 20
                && abs(($0.actualISO ?? -1)-($0.requestedISO ?? -100)) < 1
        }
        app.buttons["camera-parameter-aperture"].tap()
        let fixedAperture = app.buttons["camera-aperture-fixed"]
        let beforeLast = try cameraControlsState(app)
        if beforeLast.exposurePolicy?["automaticISO"] == false {
            wait(fixedAperture)
            XCTAssertTrue(fixedAperture.isEnabled, "S must allow the explicitly requested fully fixed tuple")
            fixedAperture.tap()
        } else if fixedAperture.exists && fixedAperture.isEnabled { fixedAperture.tap() }
        let retained = try policyCheckpoint(app, "S-last-auto-freedom-is-protected")
        XCTAssertEqual(retained.mode, "shutterPriority", "S controls silently entered M")
        XCTAssertTrue(retained.exposurePolicy?["automaticISO"] == true || retained.exposurePolicy?["automaticAperture"] == true
                      || retained.exposurePolicy?["isManualShutterPriority"] == true)
        capture(app, "camera-priority-policy-retains-S")
        let options = try XCTUnwrap(retained.zoomOptions)
        let half = try XCTUnwrap(options.first { abs($0.displayFactor-0.5) < 0.01 })
        app.buttons["camera-lens-picker"].tap(); app.buttons["camera-zoom-" + half.id].tap()
        try waitCameraControls(app, "S-fixed-lens-fixed-ISO-retains-S") {
            $0.mode == "shutterPriority" && $0.selectedZoomID == half.id && $0.automaticISO == false
                && $0.exposurePolicy?["isManualShutterPriority"] == true
        }
        app.buttons["camera-parameter-exposure"].tap()
        XCTAssertFalse(app.sliders["camera-ev-slider"].exists)
        let meter = app.descendants(matching: .any).matching(identifier: "camera-ev-meter").firstMatch
        wait(meter); XCTAssertTrue(meter.label.contains("S"), "Manual S metering is incorrectly labeled M")
        capture(app, "camera-S-fixed-lens-ISO-and-meter")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraPreviewKeepsPhysicalFrameAcrossGravity() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let preview = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
        wait(preview)
        // Force a scene/orientation update after launch, rather than reading its initial unknown scene state.
        XCUIDevice.shared.orientation = .landscapeLeft
        try waitCameraControls(app, "centered-preview-initial-scene-ready") { $0.interfaceOrientation == UIInterfaceOrientation.portrait.rawValue && $0.layoutOrientation == UIDeviceOrientation.landscapeLeft.rawValue }
        XCUIDevice.shared.orientation = .portrait
        try waitCameraControls(app, "centered-preview-portrait-reference") { $0.layoutOrientation == UIDeviceOrientation.portrait.rawValue }
        let reference = preview.frame
        XCTAssertEqual(reference.width / reference.height, 3.0 / 4.0, accuracy: 0.01,
                       "Ordinary camera viewfinder is not the physical 3:4 photo rectangle")
        let headers = ["camera-close", "camera-position", "camera-resolution", "camera-flash", "camera-settings"]
        let captures = ["camera-mode-picker", "camera-capture", "camera-lens-picker"]
        let parameters = ["whiteBalance", "aperture", "shutter", "iso", "exposure"].map { "camera-parameter-" + $0 }
        for physical: UIDeviceOrientation in [.portrait, .landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            let state = try waitCameraControls(app, "centered-preview-gravity-\(physical.rawValue)") {
                $0.layoutOrientation == physical.rawValue && $0.interfaceOrientation == UIInterfaceOrientation.portrait.rawValue
            }
            let photo = preview.frame, bounds = app.frame
            XCTAssertEqual(photo.midX, bounds.midX, accuracy: 1, "Live preview is not centered horizontally in the fixed app window")
            XCTAssertEqual(photo.midY, bounds.midY, accuracy: 1, "Live preview is not centered vertically in the fixed app window")
            XCTAssertEqual(photo.minX, reference.minX, accuracy: 1)
            XCTAssertEqual(photo.minY, reference.minY, accuracy: 1)
            XCTAssertEqual(photo.width, reference.width, accuracy: 1)
            XCTAssertEqual(photo.height, reference.height, accuracy: 1)
            XCTAssertEqual(photo.width / photo.height, 3.0 / 4.0, accuracy: 0.01,
                           "Live preview changed its physical photo aspect across gravity")
            XCTAssertTrue(bounds.insetBy(dx: -0.75, dy: -0.75).contains(photo),
                          "Photo viewfinder escaped the fixed app window: \(photo) in \(bounds)")
            XCTAssertLessThan(photo.height, bounds.height - 1,
                              "Photo viewfinder still fills the window instead of showing the complete 3:4 frame")
            XCTAssertEqual(app.buttons.count, headers.count + captures.count + parameters.count, "Decorative chrome introduced an extra accessible control")
            for id in headers + captures + parameters {
                XCTAssertEqual(app.buttons.matching(identifier: id).count, 1, "Decorative copies duplicated an accessible camera control: \(id)")
            }
            XCTAssertLessThanOrEqual(app.staticTexts.matching(NSPredicate(format: "label == %@", "AUTO")).count, 1,
                                     "Decorative outline copies are exposed as duplicate mode labels")
            print("FILMSIM_CAMERA_ACCESSIBILITY physical=\(physical.rawValue) buttons=\(app.buttons.count) autoLabels=\(app.staticTexts.matching(NSPredicate(format: "label == %@", "AUTO")).count)")
            let frames = (headers + captures + parameters).map { app.buttons[$0].frame }
            for (id, frame) in zip(headers + captures + parameters, frames) {
                XCTAssertTrue(bounds.insetBy(dx: -0.75, dy: -0.75).contains(frame), "Control outside the app window: \(id) \(frame)")
            }
            for i in frames.indices { for j in frames.indices where j > i {
                XCTAssertFalse(frames[i].insetBy(dx: 0.5, dy: 0.5).intersects(frames[j].insetBy(dx: 0.5, dy: 0.5)),
                               "Interactive camera controls overlap: \((headers + captures + parameters)[i]) / \((headers + captures + parameters)[j])")
            } }
            if let window = state.windowFrame, let inset = state.windowSafeInsets, window.count == 4, inset.count == 4, window[2] > 0 {
                let safe = CGRect(x: window[0]+inset[1], y: window[1]+inset[0], width: window[2]-inset[1]-inset[3], height: window[3]-inset[0]-inset[2])
                for (id, frame) in zip(headers + captures + parameters, frames) {
                    XCTAssertTrue(safe.insetBy(dx: -0.75, dy: -0.75).contains(frame), "Control enters native unsafe area: \(id) \(frame), safe=\(safe)")
                }
                print("FILMSIM_CAMERA_SAFE_BOUNDS physical=\(physical.rawValue) safe=\(safe) controls=\(frames)")
            }
            let logicalPhoto = cameraLogicalFrame(photo, physical: physical)
            let logicalParameters = parameters.map { cameraLogicalFrame(app.buttons[$0].frame, physical: physical) }
            for frame in logicalParameters { XCTAssertEqual(frame.midY, logicalParameters[0].midY, accuracy: 2, "Parameter row is not one logical row") }
            let logicalHeaders = headers.map { cameraLogicalFrame(app.buttons[$0].frame, physical: physical) }
            for frame in logicalHeaders { XCTAssertEqual(frame.midY, logicalHeaders[0].midY, accuracy: 2, "Header is not one logical row") }
            let logicalShutter = cameraLogicalFrame(app.buttons["camera-capture"].frame, physical: physical)
            if physical.isLandscape {
                for id in captures {
                    let frame = cameraLogicalFrame(app.buttons[id].frame, physical: physical)
                    XCTAssertGreaterThan(frame.midX, logicalPhoto.maxX, "Landscape capture column must remain right of the photo: \(id)")
                }
                XCTAssertGreaterThan(logicalShutter.midX, logicalPhoto.maxX,
                                     "Landscape shutter must remain in the right capture column outside the photo")
                XCTAssertGreaterThan(logicalParameters[0].midY, logicalPhoto.midY, "Landscape parameter row escaped its original lower position")
            } else {
                XCTAssertGreaterThan(app.buttons["camera-capture"].frame.minY, photo.maxY,
                                     "Portrait shutter must remain below the photo")
                XCTAssertGreaterThan(logicalParameters[0].minY, photo.maxY,
                                     "Portrait parameter row must remain below the photo")
                XCTAssertLessThan(logicalParameters[0].maxY, app.buttons["camera-capture"].frame.minY)
            }
            print("FILMSIM_CAMERA_PHOTO_FRAME_PREVIEW physical=\(physical.rawValue) frame=\(photo) app=\(bounds)")
            capture(app, "camera-centered-preview-controls-physical-\(physical.rawValue)")
        }
        app.buttons["camera-close"].tap(); wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraAperturePriorityKeepsAutomaticShutter() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        app.buttons["camera-mode-picker"].tap()
        app.buttons["camera-mode-aperturePriority"].tap()
        try waitCameraControls(app, "A-mode-selected-explicitly") { $0.mode == "aperturePriority" }
        app.buttons["camera-parameter-shutter"].tap()
        wait(app.descendants(matching: .any).matching(identifier: "camera-parameter-controls").firstMatch)
        wait(app.descendants(matching: .any).matching(identifier: "camera-shutter-auto-readout").firstMatch)
        capture(app, "camera-A-automatic-shutter-card")
        let manual = app.buttons["手动"].firstMatch
        XCTAssertFalse(manual.exists && manual.isEnabled, "A mode offers a shutter action that silently enters M")
        XCTAssertFalse(app.sliders["camera-shutter-slider"].exists, "A mode exposes a manual shutter slider")
        if manual.exists && manual.isEnabled { manual.tap() }
        let after = try cameraControlsState(app)
        print("FILMSIM_CAMERA_A_SHUTTER afterAttemptedManualMode=\(after.mode)")
        XCTAssertEqual(after.mode, "aperturePriority", "Opening or adjusting another parameter silently changed the selected exposure mode")
        capture(app, "camera-A-shutter-mode-preservation")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraAutoModeBadgeStaysOnOneLine() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let mode = app.buttons["camera-mode-picker"]
        let caption = mode.staticTexts["AUTO"]
        wait(caption)
        print("FILMSIM_CAMERA_AUTO_BADGE caption=\(caption.frame) control=\(mode.frame)")
        capture(app, "camera-auto-mode-badge-single-line")
        XCTAssertLessThan(caption.frame.height, 20, "AUTO caption wrapped to more than one line")
        XCTAssertGreaterThan(caption.frame.width, caption.frame.height, "AUTO caption has a multi-line aspect")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraRedesignDefaultPreviewAndCollapsedPanel() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let region = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
        let legacy = app.descendants(matching: .any).matching(identifier: "camera-preview").firstMatch
        let preview = region.exists ? region : legacy
        wait(preview)
        let panel = app.descendants(matching: .any).matching(identifier: "camera-parameter-controls").firstMatch
        print("FILMSIM_CAMERA_REDESIGN_DEFAULT bounds=\(app.frame) preview=\(preview.frame) panelExists=\(panel.exists)")
        capture(app, "camera-redesign-default-large-preview-and-no-panel")
        XCTAssertFalse(panel.exists, "Camera opens with a parameter panel before the user selects a parameter")
        XCTAssertGreaterThan(preview.frame.height, app.frame.height*0.55, "Default camera preview is crowded by always-visible control panels")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraRedesignParameterRowAndModeLensPopovers() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let shutter = app.buttons["camera-capture"], mode = app.buttons["camera-mode-picker"], lens = app.buttons["camera-lens-picker"]
        wait(shutter); wait(mode); wait(lens)
        XCTAssertLessThan(lens.frame.maxX, shutter.frame.minX, "Physical lens control must remain left of the shutter")
        XCTAssertGreaterThan(mode.frame.minX, shutter.frame.maxX, "Mode control must remain right of the shutter")
        XCTAssertEqual(lens.frame.midY, shutter.frame.midY, accuracy: 3)
        XCTAssertEqual(mode.frame.midY, shutter.frame.midY, accuracy: 3)
        let parameters = ["whiteBalance", "aperture", "shutter", "iso", "exposure"].map { app.buttons["camera-parameter-" + $0] }
        for control in parameters {
            wait(control)
            XCTAssertLessThan(control.frame.maxY, shutter.frame.minY, "A parameter button overlaps or falls below the shutter")
            XCTAssertEqual(control.frame.midY, parameters[0].frame.midY, accuracy: 2, "The five parameters do not form one row")
        }
        XCTAssertFalse(app.buttons["camera-mode-manual"].exists, "Mode choices remain permanently expanded")
        XCTAssertFalse(app.buttons["camera-lens-controls-ultra"].exists, "Lens choices remain permanently expanded")
        mode.tap()
        for name in ["auto", "aperturePriority", "shutterPriority", "manual"] { wait(app.buttons["camera-mode-" + name]) }
        app.buttons["camera-mode-manual"].tap()
        try waitCameraControls(app, "mode-popover-selects-manual") { $0.mode == "manual" }
        XCTAssertFalse(app.buttons["camera-mode-manual"].exists, "Mode popup did not close after selection")
        lens.tap()
        let options = try XCTUnwrap(try cameraControlsState(app).zoomOptions)
        let half = try XCTUnwrap(options.first { abs($0.displayFactor-0.5) < 0.01 })
        wait(app.buttons["camera-zoom-" + half.id])
        app.buttons["camera-zoom-" + half.id].tap()
        try waitCameraControls(app, "lens-popover-selects-physical-ultra") { $0.selectedLensID == "controls-ultra" }
        XCTAssertTrue(app.buttons["camera-zoom-" + half.id].exists, "Quick zoom rail collapsed after selection")
        XCTAssertLessThan(lens.frame.maxX, shutter.frame.minX)
        XCTAssertGreaterThan(mode.frame.minX, shutter.frame.maxX)
        capture(app, "camera-redesign-mode-and-physical-lens-badges")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testCameraSupportedManualWhiteBalanceLayoutAndWhiteShutter() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment()
        let shutter = app.buttons["camera-capture"], close = app.buttons["camera-close"]
        wait(shutter); wait(close)
        XCTAssertTrue(shutter.isEnabled)
        let rgb = try screenshotRGB(app, frame: CGRect(x: shutter.frame.midX-4, y: shutter.frame.midY-4, width: 8, height: 8))
        XCTAssertGreaterThan(rgb.min() ?? 0, 0.94, "Enabled shutter center is not white: \(rgb)")
        XCTAssertLessThan((rgb.max() ?? 1)-(rgb.min() ?? 0), 0.03, "Shutter still has an accent color: \(rgb)")
        let sideLabels = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "拍后直接编辑", "原片自动另存", "原片保存于"))
        XCTAssertEqual(sideLabels.count, 0, "Removed side labels remain beside the shutter")
        app.buttons["camera-parameter-whiteBalance"].tap()
        let manualWhiteBalance = app.buttons["camera-wb-manual"]
        wait(manualWhiteBalance); manualWhiteBalance.tap()
        let temperature = app.sliders["camera-wb-temperature"], tint = app.sliders["camera-wb-tint"]
        wait(temperature); wait(tint)
        let area = app.descendants(matching: .any).matching(identifier: "camera-parameter-controls").firstMatch
        let row = app.descendants(matching: .any).matching(identifier: "camera-shutter-row").firstMatch
        wait(area); wait(row)
        func assertWBGeometry() {
            XCTAssertTrue(temperature.isHittable && tint.isHittable, "Manual white-balance sliders are covered or outside the viewport")
            XCTAssertTrue(area.frame.insetBy(dx: -1, dy: -1).contains(temperature.frame), "Temperature slider escaped its parameter area")
            XCTAssertTrue(area.frame.insetBy(dx: -1, dy: -1).contains(tint.frame), "Tint slider escaped its parameter area")
            if !XCUIDevice.shared.orientation.isLandscape {
                XCTAssertLessThanOrEqual(area.frame.maxY, row.frame.minY+1, "Parameter controls intersect the shutter row")
            }
            XCTAssertFalse(temperature.frame.intersects(tint.frame), "Manual white-balance sliders overlap each other")
            XCTAssertFalse(temperature.frame.intersects(shutter.frame), "Temperature slider overlaps the shutter")
            XCTAssertFalse(tint.frame.intersects(shutter.frame), "Tint slider overlaps the shutter")
        }
        assertWBGeometry()
        let initial = try cameraControlsState(app)
        drag(temperature, from: initial.temperature, to: 7_250, range: 2_000...10_000)
        try waitCameraControls(app, "temperature-real-drag-updates-control") { abs($0.temperature-initial.temperature) > 800 }
        drag(tint, from: initial.tint, to: 37, range: -150...150)
        try waitCameraControls(app, "tint-real-drag-updates-control") { $0.tint > initial.tint+15 && !$0.whiteBalanceAuto }
        assertWBGeometry()
        capture(app, "camera-supported-wb-portrait")
        let initialCaption = UIImage(cgImage: try screenshotCropped(app, frame: app.buttons["camera-mode-picker"].frame)).pngData()
        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            try waitCameraControls(app, "manual-wb-physical-\(physical.rawValue)") {
                $0.physicalOrientation == physical.rawValue && $0.interfaceOrientation == UIInterfaceOrientation.portrait.rawValue
                    && $0.layoutOrientation == physical.rawValue && $0.gravityLandscape == true
            }
            XCTAssertLessThan(app.frame.width, app.frame.height)
            assertWBGeometry()
            assertGravityCameraGeometry(app, physical: physical)
            if physical == .landscapeLeft {
                let daylight = app.buttons["camera-wb-preset-5500"]
                wait(daylight)
                XCTAssertTrue(daylight.isHittable, "Gravity landscape preset is clipped or outside the rotated card")
                daylight.tap()
                try waitCameraControls(app, "gravity-landscape-daylight-preset-applies") {
                    $0.whiteBalanceSelection == "daylight" && abs($0.temperature-5_500) < 1 && abs($0.tint) < 1
                }
                assertWhiteBalanceSelection(app, id: "camera-wb-preset-5500")
                capture(app, "camera-WB-landscape-preset-selected")
                manualWhiteBalance.tap()
                try waitCameraControls(app, "gravity-landscape-preset-to-manual-preserves-pair") {
                    $0.whiteBalanceSelection == "manual" && abs($0.temperature-5_500) < 1 && abs($0.tint) < 1
                }
                assertWBGeometry()
                capture(app, "camera-supported-wb-gravity-daylight-preset-applied")
            }
            let rotated = UIImage(cgImage: try screenshotCropped(app, frame: app.buttons["camera-mode-picker"].frame))
            XCTAssertNotEqual(rotated.pngData(), initialCaption, "Mode caption pixels did not rotate inside the fixed control")
            let attachment = XCTAttachment(image: rotated); attachment.name = "camera-mode-caption-physical-\(physical.rawValue)"; attachment.lifetime = .keepAlways; add(attachment)
            capture(app, "camera-supported-wb-physical-\(physical.rawValue)")
        }
        close.tap()
        wait(app.staticTexts["camera-controls-closed"])
        XCTAssertFalse(shutter.exists)
        XCTAssertEqual(try cameraControlsState(app).handoffRequests, 0)
        print("FILMSIM_CAMERA_WHITE_SHUTTER rgb=\(rgb)")
    }

    @MainActor
    func testCameraContinuousApertureAndExplicitHighResolutionSelection() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = try cameraControlsExperiment(settingsOverlap: true)
        try selectCameraMode(app, "manual")
        app.buttons["camera-parameter-aperture"].tap()
        let aperture = app.sliders["camera-aperture-slider"]
        wait(aperture)
        let initial = try cameraControlsState(app)
        // The control is a hardware-stop selector: each gesture must submit a
        // reported physical stop rather than an arbitrary in-between f-number.
        aperture.adjust(toNormalizedSliderPosition: 0.05)
        let first = try waitCameraControls(app, "hardware-aperture-real-first-stop") {
            abs($0.aperture-1.48) < 0.02 && abs($0.actualAperture-$0.aperture) < 0.03
        }
        aperture.adjust(toNormalizedSliderPosition: 0.95)
        let changed = try waitCameraControls(app, "hardware-aperture-real-second-stop") {
            abs($0.aperture-4) < 0.02 && abs($0.aperture-first.aperture) > 1 &&
                abs($0.actualAperture-$0.aperture) < 0.03
        }
        XCTAssertNotEqual(changed.aperture, initial.aperture, accuracy: 0.001,
                          "A hardware-stop drag did not change the requested aperture")
        XCTAssertEqual(changed.mode, "manual")
        let resolution = app.buttons["camera-resolution"]
        wait(resolution)
        resolution.tap()
        guard app.buttons["camera-raw-format-bayer"].exists && app.buttons["camera-raw-format-appleProRAW"].exists else {
            capture(app, "camera-format-before-top-panel-missing-RAW-ProRAW")
            app.buttons["camera-parameter-close"].tap()
            app.buttons["camera-settings"].tap()
            wait(app.descendants(matching: .any).matching(identifier: "camera-raw-format").firstMatch)
            capture(app, "camera-format-before-RAW-still-inside-settings")
            app.buttons["完成"].tap()
            app.buttons["camera-close"].tap(); wait(app.staticTexts["camera-controls-closed"])
            XCTFail("Supported RAW/ProRAW formats are missing from the top pixel panel and remain in Settings")
            return
        }
        let small = app.buttons["camera-resolution-4032x3024"]
        let large = app.buttons["camera-resolution-8064x6048"]
        let bayer = app.buttons["camera-raw-format-bayer"], proRAW = app.buttons["camera-raw-format-appleProRAW"]
        wait(small)
        XCTAssertFalse(large.exists, "Bayer silently offered a ProRAW-only size")
        app.buttons["camera-parameter-close"].tap()
        app.buttons["camera-parameter-iso"].tap()
        let manualISO = app.sliders["camera-iso-slider"]
        wait(manualISO); manualISO.adjust(toNormalizedSliderPosition: 0.75)
        try waitCameraControls(app, "format-case-nondefault-manual-ISO") { ($0.requestedISO ?? 0) > 300 }
        app.buttons["camera-parameter-shutter"].tap()
        let manualShutter = app.sliders["camera-shutter-slider"]
        wait(manualShutter); manualShutter.adjust(toNormalizedSliderPosition: 0.62)
        try waitCameraControls(app, "format-case-nondefault-manual-shutter") { abs(($0.requestedShutterSeconds ?? 0)-0.008) > 0.003 }
        app.buttons["camera-parameter-whiteBalance"].tap()
        app.buttons["camera-wb-manual"].tap()
        let temperature = app.sliders["camera-wb-temperature"], tint = app.sliders["camera-wb-tint"]
        wait(temperature); wait(tint)
        let beforeWB = try cameraControlsState(app)
        drag(temperature, from: beforeWB.temperature, to: 7_250, range: 2_000...10_000)
        drag(tint, from: beforeWB.tint, to: 37, range: -150...150)
        try waitCameraControls(app, "format-case-manual-WB-configured") {
            $0.whiteBalanceSelection == "manual" && $0.temperature > 6_500 && $0.tint > 20
                && $0.isUpdatingCaptureConfiguration == false && $0.settingsRequestVersion == $0.settingsAppliedVersion
                && app.buttons["camera-lens-picker"].isEnabled
        }
        app.buttons["camera-lens-picker"].tap()
        let two = try XCTUnwrap(try cameraControlsState(app).zoomOptions?.first { abs($0.displayFactor-2) < 0.01 })
        app.buttons["camera-zoom-" + two.id].tap()
        let preserved = try waitCameraControls(app, "format-case-2x-and-manual-state-settled") {
            $0.mode == "manual" && $0.whiteBalanceSelection == "manual" && $0.selectedZoomID == two.id
                && $0.isApplyingSettings == false && $0.isUpdatingCaptureConfiguration == false
                && $0.settingsRequestVersion != nil && $0.settingsRequestVersion == $0.settingsAppliedVersion
                && resolution.isEnabled
        }
        resolution.tap()
        func checkpoint(_ raw: String, _ dimensions: String, _ label: String) throws -> CameraControlsObservation {
            let state = try waitCameraControls(app, label) {
                $0.rawFormat == raw && $0.selectedDimensionsID == dimensions && $0.appliedRAWFormat == raw
                    && $0.appliedPhotoDimensionsID == dimensions
                    && $0.settingsRequestVersion != nil && $0.settingsRequestVersion == $0.settingsAppliedVersion
                    && $0.isApplyingSettings == false && $0.isUpdatingCaptureConfiguration == false
            }
            XCTAssertEqual(state.mode, preserved.mode, "Format/size selection changed exposure mode")
            XCTAssertEqual(state.whiteBalanceSelection, preserved.whiteBalanceSelection)
            XCTAssertEqual(state.temperature, preserved.temperature, accuracy: 0.1, "Format/size selection reset requested WB temperature")
            XCTAssertEqual(state.tint, preserved.tint, accuracy: 0.1, "Format/size selection reset requested WB tint")
            XCTAssertEqual(state.aperture, preserved.aperture, accuracy: 0.01)
            XCTAssertEqual(state.requestedISO, preserved.requestedISO, "Format/size selection reset manual ISO")
            XCTAssertEqual(state.requestedShutterSeconds, preserved.requestedShutterSeconds, "Format/size selection reset manual shutter")
            XCTAssertEqual(state.automaticISO, preserved.automaticISO)
            XCTAssertEqual(state.automaticAperture, preserved.automaticAperture)
            XCTAssertEqual(state.displayZoomFactor ?? 0, 2, accuracy: 0.001, "Format/size selection lost the2× field of view")
            XCTAssertEqual(state.selectedZoomID, two.id)
            XCTAssertNil(state.error)
            XCTAssertEqual(state.handoffRequests, 0)
            XCTAssertNil(state.actualRAWDimensionsID, "Controls-only simulation claimed an actual captured RAW")
            XCTAssertTrue(bayer.exists && proRAW.exists && bayer.isHittable && proRAW.isHittable, "Top format panel dismissed or jumped into Settings")
            let selectedFormat = raw == "bayer" ? bayer : proRAW
            XCTAssertTrue(selectedFormat.isSelected || (selectedFormat.value as? String) == "已选择")
            let selectedSize = dimensions == "8064x6048" ? large : small
            XCTAssertTrue(selectedSize.isSelected || (selectedSize.value as? String) == "已选择")
            let header = String(describing: resolution.value ?? resolution.label)
            XCTAssertTrue(header.contains(raw == "bayer" ? "RAW" : "ProRAW"), "Header does not expose the chosen RAW format: \(header)")
            if raw == "bayer" { XCTAssertFalse(header.contains("ProRAW")) }
            XCTAssertTrue(header.contains(dimensions == "8064x6048" ? "48" : "12"), "Header lost the requested MP readout: \(header)")
            let marker = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
            print("FILMSIM_CAMERA_FORMAT \(label) " + (marker.value as? String ?? "{}"))
            return state
        }
        proRAW.tap()
        _ = try checkpoint("appleProRAW", "4032x3024", "first-ProRAW-preserves-12MP")
        large.tap()
        _ = try checkpoint("appleProRAW", "8064x6048", "explicit-ProRAW-48MP")
        capture(app, "camera-top-format-ProRAW-48MP-with-manual-state")
        bayer.tap()
        _ = try checkpoint("bayer", "4032x3024", "Bayer-restores-native-12MP")
        XCTAssertFalse(large.exists, "Bayer panel offers a ProRAW-only48MP choice")
        proRAW.tap()
        _ = try checkpoint("appleProRAW", "8064x6048", "ProRAW-remembers-explicit-48MP")
        small.tap()
        _ = try checkpoint("appleProRAW", "4032x3024", "explicit-ProRAW-12MP")
        bayer.tap()
        _ = try checkpoint("bayer", "4032x3024", "Bayer-12MP-second-roundtrip")
        proRAW.tap()
        let beforeRapid = try checkpoint("appleProRAW", "4032x3024", "ProRAW-remembers-explicit-12MP")
        capture(app, "camera-top-format-ProRAW-12MP-preserves-selection")
        var pendingObserved = false
        var maximumUnappliedRequests: UInt64 = 0
        for button in [bayer, proRAW, bayer, proRAW] {
            XCTAssertTrue(button.isEnabled)
            button.tap()
            let inFlight = try cameraControlsState(app)
            if inFlight.isApplyingSettings == true, let requested = inFlight.settingsRequestVersion,
               let applied = inFlight.settingsAppliedVersion, requested > applied {
                pendingObserved = true; maximumUnappliedRequests = max(maximumUnappliedRequests, requested-applied)
                print("FILMSIM_CAMERA_FORMAT_IN_FLIGHT requested=\(requested) applied=\(applied) raw=\(inFlight.rawFormat)")
            }
        }
        let afterRapid = try checkpoint("appleProRAW", "4032x3024", "rapid-format-last-request-is-applied")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(afterRapid.settingsRequestVersion), try XCTUnwrap(beforeRapid.settingsRequestVersion)+4)
        for button in [large, small, large] {
            button.tap()
            let inFlight = try cameraControlsState(app)
            if inFlight.isApplyingSettings == true, let requested = inFlight.settingsRequestVersion,
               let applied = inFlight.settingsAppliedVersion, requested > applied {
                pendingObserved = true; maximumUnappliedRequests = max(maximumUnappliedRequests, requested-applied)
                print("FILMSIM_CAMERA_FORMAT_IN_FLIGHT requested=\(requested) applied=\(applied) size=\(inFlight.selectedDimensionsID)")
            }
        }
        let final = try checkpoint("appleProRAW", "8064x6048", "rapid-size-last-request-is-applied")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(final.settingsRequestVersion), try XCTUnwrap(afterRapid.settingsRequestVersion)+3)
        XCTAssertTrue(pendingObserved, "Injected delayed worker was never observed in flight")
        XCTAssertGreaterThan(maximumUnappliedRequests, 1, "Rapid taps never overlapped; this run did not exercise pending settings")
        XCTAssertGreaterThan(try XCTUnwrap(final.settingsCoalescedRequestCount), try XCTUnwrap(beforeRapid.settingsCoalescedRequestCount),
                             "Rapid delayed requests did not actually replace any pending work")
        print("FILMSIM_CAMERA_FORMAT_PENDING_OBSERVED \(pendingObserved) maximumUnappliedRequests=\(maximumUnappliedRequests)")
        capture(app, "camera-top-format-rapid-latest-ProRAW-48MP")
        app.buttons["camera-parameter-close"].tap()
        app.buttons["camera-settings"].tap()
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-raw-format").firstMatch.exists, "Settings still contains the old RAW menu")
        XCTAssertFalse(bayer.exists || proRAW.exists || small.exists || large.exists, "Settings still exposes format/size selectors")
        capture(app, "camera-settings-format-selectors-removed")
        app.buttons["完成"].tap()
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    private func cameraLogicalFrame(_ frame: CGRect, physical: UIDeviceOrientation) -> CGRect {
        let angle: CGFloat = physical == .landscapeLeft ? .pi/2 : (physical == .landscapeRight ? -.pi/2 : 0)
        return frame.applying(CGAffineTransform(rotationAngle: -angle))
    }

    @MainActor
    private func assertGravityCameraGeometry(_ app: XCUIApplication, physical: UIDeviceOrientation) {
        let shutter = cameraLogicalFrame(app.buttons["camera-capture"].frame, physical: physical)
        let mode = cameraLogicalFrame(app.buttons["camera-mode-picker"].frame, physical: physical)
        let lens = cameraLogicalFrame(app.buttons["camera-lens-picker"].frame, physical: physical)
        let parameters = ["whiteBalance", "aperture", "shutter", "iso", "exposure"].map {
            cameraLogicalFrame(app.buttons["camera-parameter-" + $0].frame, physical: physical)
        }
        for frame in parameters {
            XCTAssertEqual(frame.midY, parameters[0].midY, accuracy: 3, "Five parameters do not form a row in the gravity-selected logical layout")
            XCTAssertFalse(frame.intersects(shutter), "Parameter row intersects the shutter")
        }
        if physical.isLandscape {
            XCTAssertEqual(mode.midX, shutter.midX, accuracy: 4, "Mode and shutter do not share the logical right column")
            XCTAssertEqual(lens.midX, shutter.midX, accuracy: 4, "Lens and shutter do not share the logical right column")
            XCTAssertLessThan(mode.maxY, shutter.minY, "Mode must be above the shutter in the logical landscape capture column")
            XCTAssertGreaterThan(lens.minY, shutter.maxY, "Lens must be below the shutter in the logical landscape capture column")
            let preview = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
            let photo = cameraLogicalFrame(preview.frame, physical: physical)
            XCTAssertGreaterThan(photo.width, photo.height, "Landscape viewfinder did not select the wide composition")
            XCTAssertGreaterThan(shutter.midX, photo.midX, "Landscape capture column moved to the logical left of the photograph")
        } else {
            XCTAssertLessThan(lens.maxX, shutter.minX)
            XCTAssertGreaterThan(mode.minX, shutter.maxX)
            XCTAssertLessThan(parameters[0].maxY, shutter.minY)
        }
        print("FILMSIM_CAMERA_GRAVITY physical=\(physical.rawValue) app=\(app.frame) logicalShutter=\(shutter) logicalMode=\(mode) logicalLens=\(lens) parameters=\(parameters)")
    }

    @MainActor
    private func waitForExpectedDuoCameraLayout(_ canvas: XCUIElement) {
        guard let expected = ProcessInfo.processInfo.environment["FILMSIM_DUO_EXPECTED_CAMERA_LAYOUT"], !expected.isEmpty else { return }
        XCTAssertTrue(["portrait", "landscape"].contains(expected), "Invalid expected Duo camera layout: \(expected)")
        print("FILMSIM_DUO_AWAIT_CAMERA_LAYOUT expected=\(expected) actualBounds=\(canvas.frame)")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let bounds = canvas.frame
            guard bounds.width > 0, bounds.height > 0, bounds.width != bounds.height else { return false }
            return (bounds.width > bounds.height ? "landscape" : "portrait") == expected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed,
                       "Device Hub must place Duo at the requested actual camera window layout")
        print("FILMSIM_DUO_EXPECTED_CAMERA_LAYOUT expected=\(expected) actualBounds=\(canvas.frame)")
    }

    @MainActor
    private func assertDuoCameraScene(_ app: XCUIApplication, expandedNativeWindow: Bool) {
        struct Scene: Decodable {
            let expandedDisplay: Bool
            let supportedMask: UInt
            let activationState: Int
            let interfaceOrientation: Int
            let interfaceOrientationLocked: Bool?
            let windowFrame: [Double]
        }
        let probe = app.descendants(matching: .any).matching(identifier: "camera-orientation-policy").firstMatch
        guard probe.exists else { return }
        func snapshot() -> Scene? {
            guard let raw = probe.value as? String else { return nil }
            return try? JSONDecoder().decode(Scene.self, from: Data(raw.utf8))
        }
        print("FILMSIM_DUO_CAMERA_SCENE \(probe.value as? String ?? "unavailable")")
        let expandedMask = UIInterfaceOrientationMask([.portrait, .landscapeLeft, .landscapeRight]).rawValue
        let synced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = snapshot() else { return false }
            if expandedNativeWindow { return state.expandedDisplay && state.supportedMask == expandedMask }
            return state.supportedMask == expandedMask
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [synced], timeout: 5), .completed,
                       "Camera expanded environment and shared orientation policy did not synchronize")
        guard let state = snapshot() else { XCTFail("Cannot decode camera orientation policy"); return }
        print("FILMSIM_DUO_CAMERA_SCENE \(probe.value as? String ?? "unavailable")")
        // Hinge availability, not the open/closed state, decides the mask:
        // the outer display must rotate together with the gallery and editor.
        XCTAssertEqual(state.supportedMask, expandedMask, "Any hinged display must allow both landscape directions")
        if expandedNativeWindow {
            XCTAssertTrue(state.expandedDisplay, "Native camera window lost its expanded-display environment")
            XCTAssertEqual(state.activationState, 0, "Expanded camera scene must be foreground active")
            XCTAssertEqual(state.interfaceOrientationLocked, false, "Expanded camera scene must not retain an orientation lock")
        }
        XCTAssertEqual(state.windowFrame.count, 4)
        guard state.windowFrame.count == 4 else { return }
        XCTAssertGreaterThan(state.windowFrame[2], 0)
        XCTAssertGreaterThan(state.windowFrame[3], 0)
        if state.windowFrame[2] > state.windowFrame[3] {
            XCTAssertTrue([UIInterfaceOrientation.landscapeLeft.rawValue, UIInterfaceOrientation.landscapeRight.rawValue]
                .contains(state.interfaceOrientation), "Wide actual scene window must have a landscape interface orientation")
        } else if state.expandedDisplay {
            XCTAssertTrue([UIInterfaceOrientation.portrait.rawValue, UIInterfaceOrientation.portraitUpsideDown.rawValue]
                .contains(state.interfaceOrientation), "Tall expanded scene window must have a portrait interface orientation")
        } else {
            XCTAssertEqual(state.interfaceOrientation, UIInterfaceOrientation.portrait.rawValue,
                           "Closed portrait scene window must retain its original portrait interface orientation")
        }
    }

    @MainActor
    private func assertDuoCameraErgonomicLayout(_ app: XCUIApplication, backgroundSystemBars: Bool = false,
                                               expandedNativeWindow: Bool = false) {
        let shutter = app.buttons["camera-capture"], close = app.buttons["camera-close"]
        let mode = app.buttons["camera-mode-picker"], lens = app.buttons["camera-lens-picker"]
        wait(shutter); wait(close)
        // Keep this before the chrome checks so the previous 44-point native
        // toolbar shutter fails on the actual ergonomic regression.
        XCTAssertEqual(shutter.frame.width, 72, accuracy: 1, "Duo must retain the 72-point camera shutter")
        XCTAssertEqual(shutter.frame.height, 72, accuracy: 1, "Duo must retain the 72-point camera shutter")
        wait(mode); wait(lens)
        XCTAssertTrue(close.isHittable, "Camera close must remain usable without camera hardware")
        XCTAssertNil(nativeToolbarButton(app, identifier: "camera-close", label: close.label),
                     "Camera close must remain in the custom camera layout")
        XCTAssertNil(nativeToolbarButton(app, identifier: "camera-capture", label: shutter.label),
                     "Camera shutter must remain in the custom camera layout")
        if !backgroundSystemBars {
            XCTAssertEqual(app.navigationBars.count, 0, "Camera must retain its custom ergonomic controls")
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch.exists,
                           "Standalone camera must not acquire the gallery/editor system bars")
        }
        let canvas = app.descendants(matching: .any).matching(identifier: "camera-layout-canvas").firstMatch
        let row = app.descendants(matching: .any).matching(identifier: "camera-shutter-row").firstMatch
        let preview = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
        wait(canvas); wait(row); wait(preview)
        if expandedNativeWindow { waitForExpectedDuoCameraLayout(canvas) }
        let bounds = canvas.frame
        XCTAssertGreaterThan(bounds.width, 0)
        XCTAssertGreaterThan(bounds.height, 0)
        print("FILMSIM_DUO_CAMERA_BOUNDS canvas=\(bounds) preview=\(preview.frame) captureRow=\(row.frame) shutter=\(shutter.frame) backgroundSystemBars=\(backgroundSystemBars)")
        assertDuoCameraScene(app, expandedNativeWindow: expandedNativeWindow || bounds.width > bounds.height)
        let layout = canvas.value as? String
        XCTAssertTrue(layout == "portrait" || layout == "landscape", "Camera must expose the existing gravity layout")
        // Compact phone windows remain portrait while their chrome follows
        // gravity. A genuinely wide camera canvas therefore uses native axes.
        // The explicit expanded gate also requires native axes in a tall window.
        if expandedNativeWindow || bounds.width > bounds.height {
            let landscape = bounds.width > bounds.height
            XCTAssertEqual(layout, landscape ? "landscape" : "portrait",
                           "Expanded Duo camera must follow the actual window axes")
            if landscape {
                XCTAssertEqual(mode.frame.midX, shutter.frame.midX, accuracy: 4,
                               "Native landscape mode and shutter must share the right column")
                XCTAssertEqual(lens.frame.midX, shutter.frame.midX, accuracy: 4,
                               "Native landscape lens and shutter must share the right column")
                XCTAssertLessThan(mode.frame.maxY, shutter.frame.minY, "Mode must be above the native landscape shutter")
                XCTAssertGreaterThan(lens.frame.minY, shutter.frame.maxY, "Lens must be below the native landscape shutter")
                XCTAssertGreaterThan(shutter.frame.midX, bounds.midX, "Native landscape shutter must stay on the right")
                XCTAssertEqual(shutter.frame.midY, preview.frame.midY, accuracy: 5,
                               "Native landscape shutter must align with the viewfinder center")
                XCTAssertGreaterThan(preview.frame.width, preview.frame.height, "Native landscape viewfinder must be wide")
            } else {
                XCTAssertEqual(shutter.frame.midX, preview.frame.midX, accuracy: 5,
                               "Native portrait shutter must stay centered at the bottom")
                XCTAssertGreaterThan(shutter.frame.midY, preview.frame.midY, "Native portrait shutter must stay below the photograph")
                XCTAssertEqual(lens.frame.midY, shutter.frame.midY, accuracy: 3)
                XCTAssertEqual(mode.frame.midY, shutter.frame.midY, accuracy: 3)
                assertGravityCameraGeometry(app, physical: .portrait)
            }
            print("FILMSIM_DUO_CAMERA_NATIVE_WINDOW layout=\(layout ?? "missing") bounds=\(bounds) preview=\(preview.frame) shutter=\(shutter.frame) mode=\(mode.frame) lens=\(lens.frame)")
            return
        }
        let physical: UIDeviceOrientation
        if layout == "landscape" {
            XCTAssertGreaterThan(abs(mode.frame.midX - shutter.frame.midX), 40,
                                 "Landscape capture controls lost their physical side-by-side placement")
            physical = mode.frame.midX > shutter.frame.midX ? .landscapeLeft : .landscapeRight
        } else {
            physical = .portrait
            XCTAssertEqual(lens.frame.midY, shutter.frame.midY, accuracy: 3)
            XCTAssertEqual(mode.frame.midY, shutter.frame.midY, accuracy: 3)
            XCTAssertEqual(shutter.frame.midX, preview.frame.midX, accuracy: 5,
                           "Portrait shutter moved away from the lower central capture position")
            XCTAssertGreaterThan(shutter.frame.midY, preview.frame.midY,
                                 "Portrait shutter moved above the lower capture area")
        }
        assertGravityCameraGeometry(app, physical: physical)
        print("FILMSIM_DUO_CAMERA_ERGONOMIC layout=\(layout ?? "missing") app=\(app.frame) shutter=\(shutter.frame) mode=\(mode.frame) lens=\(lens.frame) close=\(close.frame)")
    }

    @MainActor
    func testDuoCameraKeepsErgonomicLayout() throws {
        continueAfterFailure = false
        // Wide Duo windows use native axes; the outer portrait window keeps its
        // existing gravity layout. No capture or persistent edit is made.
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-camera-controls-experiment", "FilmSimCameraControlsExperiment-" + UUID().uuidString]
        configureMetalValidation(app)
        app.launch()
        assertDuoCameraErgonomicLayout(app)
        let state = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
        print("FILMSIM_DUO_CAMERA_ERGONOMIC_POSE \(state.value as? String ?? "unavailable")")
        capture(app, "duo-camera-retains-72pt-shutter-and-gravity-layout")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testDuoExpandedCameraUsesWindowLayout() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-camera-controls-experiment", "FilmSimCameraControlsExperiment-" + UUID().uuidString,
                               "--filmsim-orientation-regression"]
        configureMetalValidation(app)
        app.launch()
        assertDuoCameraErgonomicLayout(app, expandedNativeWindow: true)
        capture(app, "duo-expanded-camera-follows-actual-window-layout")
        app.buttons["camera-close"].tap()
        wait(app.staticTexts["camera-controls-closed"])
    }

    @MainActor
    func testDuoProductionCameraUsesExpandedWindow() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-orientation-regression"]
        configureMetalValidation(app)
        app.launch()
        let camera = app.buttons["library-camera"]
        wait(camera); camera.tap()
        wait(app.buttons["camera-close"]); wait(app.buttons["camera-capture"])
        assertDuoCameraErgonomicLayout(app, backgroundSystemBars: true, expandedNativeWindow: true)
        capture(app, "duo-production-camera-expanded-window")
        // Leave the normal camera open for Device Hub fold/foreground checks.
        // This diagnostic gate never captures, imports, deletes or edits a photo.
    }

    @MainActor
    private func duoCameraWindowFrame(_ app: XCUIApplication) -> CGRect {
        let probe = app.descendants(matching: .any).matching(identifier: "camera-orientation-policy").firstMatch
        guard let raw = probe.value as? String,
              let state = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let frame = state["windowFrame"] as? [Double], frame.count == 4 else {
            XCTFail("Missing actual UIWindow frame; Duo's application AX frame can describe its inactive display")
            return .zero
        }
        return CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
    }

    @MainActor
    func testDuoFrontCropOrientation() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-duo-camera-simulation", "--filmsim-duo-camera", "virtualFront",
                               "--filmsim-orientation-regression"]
        configureMetalValidation(app)
        app.launch()
        wait(app.buttons["library-camera"]); app.buttons["library-camera"].tap()
        let signal = app.descendants(matching: .any).matching(identifier: "duo-camera-simulation-signal").firstMatch
        wait(signal)
        let canvas = app.descendants(matching: .any).matching(identifier: "camera-layout-canvas").firstMatch
        wait(canvas); waitForExpectedDuoCameraLayout(canvas)
        func field(_ key: String) -> String {
            (signal.value as? String ?? "").split(separator: ";").map(String.init)
                .first { $0.hasPrefix(key + "=") }?.dropFirst(key.count + 1).description ?? ""
        }
        let layout = canvas.value as? String
        let screenLandscape = layout == "landscape"
        let initialRatio = screenLandscape ? 4.0 / 3.0 : 3.0 / 4.0
        func check(_ id: String, crop: String, ratio: Double) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                field("camera") == id && field("aspect") == "photo" && field("cropOrientation") == crop
                    && abs((Double(field("displayRatio")) ?? 0) - ratio) < 0.001
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed,
                           "Front photos must crop the square sensor, rather than show its full area by default")
            let viewport = signal.frame, window = duoCameraWindowFrame(app)
            XCTAssertEqual(viewport.minX, window.minX, accuracy: 1, "Preview must reach the window's left edge")
            XCTAssertEqual(viewport.minY, window.minY, accuracy: 1, "Preview must reach the window's top edge")
            XCTAssertEqual(viewport.maxX, window.maxX, accuracy: 1, "Preview must reach the window's right edge")
            XCTAssertEqual(viewport.maxY, window.maxY, accuracy: 1, "Preview must reach the window's bottom edge")
            XCTAssertEqual(field("presentation"), "aspectFill")
            let sensorCrop = field("sensorCrop").split(separator: ",").compactMap { Double($0) }
            let expectedCrop = ratio > 1 ? [0.0, 0.125, 1.0, 0.75] : [0.125, 0.0, 0.75, 1.0]
            XCTAssertEqual(sensorCrop.count, 4)
            for (actual, expected) in zip(sensorCrop, expectedCrop) { XCTAssertEqual(actual, expected, accuracy: 0.000001) }
            print("FILMSIM_DUO_FRONT_CROP signal=\(signal.value as? String ?? "missing") frame=\(signal.frame)")
        }
        check("innerFront", crop: "automatic", ratio: initialRatio)
        let cropButton = app.buttons["camera-front-crop"]
        wait(cropButton); XCTAssertTrue(cropButton.isEnabled)
        let controls = ["camera-close", "camera-front-crop", "camera-settings", "camera-capture", "camera-mode-picker",
                        "camera-lens-picker", "camera-parameter-whiteBalance", "camera-parameter-aperture",
                        "camera-parameter-shutter", "camera-parameter-iso", "camera-parameter-exposure"]
        let reference = Dictionary(uniqueKeysWithValues: controls.map { ($0, app.buttons[$0].frame) })
        func checkChrome() {
            XCTAssertEqual(canvas.value as? String, layout, "A crop choice must not rotate the camera UI")
            for id in controls {
                let actual = app.buttons[id].frame, before = reference[id]!
                XCTAssertEqual(actual.minX, before.minX, accuracy: 1, "Crop moved control: " + id)
                XCTAssertEqual(actual.minY, before.minY, accuracy: 1, "Crop moved control: " + id)
                XCTAssertEqual(actual.width, before.width, accuracy: 1, "Crop resized control: " + id)
                XCTAssertEqual(actual.height, before.height, accuracy: 1, "Crop resized control: " + id)
            }
            XCTAssertEqual(app.buttons["camera-capture"].frame.width, 72, accuracy: 1)
            XCTAssertFalse(app.buttons["camera-capture"].isEnabled)
        }
        cropButton.tap()
        check("innerFront", crop: screenLandscape ? "portrait" : "landscape", ratio: 1 / initialRatio)
        checkChrome()
        cropButton.tap()
        check("innerFront", crop: screenLandscape ? "landscape" : "portrait", ratio: initialRatio)
        checkChrome()
        // The same manual choice must apply to both physical front cameras.
        app.buttons["camera-lens-picker"].tap()
        let outer = app.buttons["duo-simulation-camera-outerFront"]
        wait(outer); outer.tap(); app.buttons["camera-parameter-close"].tap()
        check("outerFront", crop: screenLandscape ? "landscape" : "portrait", ratio: initialRatio)
        checkChrome()
        cropButton.tap()
        check("outerFront", crop: screenLandscape ? "portrait" : "landscape", ratio: 1 / initialRatio)
        checkChrome()
        app.buttons["camera-lens-picker"].tap()
        let automatic = app.buttons["duo-front-crop-automatic"]
        wait(automatic); automatic.tap()
        app.buttons["duo-simulation-camera-virtualFront"].tap()
        app.buttons["camera-parameter-close"].tap()
        check("innerFront", crop: "automatic", ratio: initialRatio)
        checkChrome()
        XCTAssertTrue((cropButton.value as? String ?? "").contains("随屏幕"))
        // Device Hub supplies actual rotations after this gate; leave automatic
        // front selection live, with no capture or photo persistence.
    }

    @MainActor
    func testDuoAllSimulatedCameras() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-duo-camera-simulation", "--filmsim-orientation-regression"]
        configureMetalValidation(app)
        app.launch()
        let camera = app.buttons["library-camera"]
        wait(camera); camera.tap()
        let signal = app.descendants(matching: .any).matching(identifier: "duo-camera-simulation-signal").firstMatch
        wait(signal)
        let canvas = app.descendants(matching: .any).matching(identifier: "camera-layout-canvas").firstMatch
        wait(canvas)
        waitForExpectedDuoCameraLayout(canvas)
        assertDuoCameraErgonomicLayout(app, backgroundSystemBars: true, expandedNativeWindow: true)
        let shutter = app.buttons["camera-capture"]
        XCTAssertFalse(shutter.isEnabled, "Test signals must never enable real RAW capture")
        func value() -> String { signal.value as? String ?? "" }
        func field(_ key: String) -> String {
            value().split(separator: ";").map(String.init).first { $0.hasPrefix(key + "=") }?
                .dropFirst(key.count + 1).description ?? ""
        }
        func checkSignal(_ id: String, aspect: String, ratio: Double) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                field("camera") == id && field("aspect") == aspect
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
            XCTAssertEqual(Double(field("landscapeRatio")) ?? 0, ratio, accuracy: 0.001)
            // Read the rendered surface's actual bounds, in addition to metadata.
            let rect = signal.frame
            XCTAssertGreaterThan(rect.width, 60); XCTAssertGreaterThan(rect.height, 60)
            XCTAssertEqual(rect.minX, duoCameraWindowFrame(app).minX, accuracy: 1)
            XCTAssertEqual(rect.minY, duoCameraWindowFrame(app).minY, accuracy: 1)
            XCTAssertEqual(rect.maxX, duoCameraWindowFrame(app).maxX, accuracy: 1)
            XCTAssertEqual(rect.maxY, duoCameraWindowFrame(app).maxY, accuracy: 1)
            XCTAssertEqual(field("presentation"), "aspectFill")
            XCTAssertEqual(shutter.frame.width, 72, accuracy: 1)
            XCTAssertEqual(shutter.frame.height, 72, accuracy: 1)
            XCTAssertFalse(shutter.isEnabled)
            print("FILMSIM_DUO_SIMULATION signal=\(value()) rect=\(rect) shutter=\(shutter.frame)")
        }
        checkSignal("rearMain", aspect: "photo", ratio: 4.0 / 3.0)
        let firstTick = field("tick")
        let advancing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !field("tick").isEmpty && field("tick") != firstTick
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [advancing], timeout: 5), .completed, "Signal must deliver changing frames")
        capture(app, "duo-simulated-rear-main")
        // The logical switch is independent of the physical-camera list. It
        // must not enable the test-signal shutter or persist a capture.
        let positionSwitch = app.buttons["camera-position"]
        wait(positionSwitch)
        XCTAssertEqual(positionSwitch.value as? String, "后置相机")
        positionSwitch.tap()
        checkSignal("innerFront", aspect: "photo", ratio: 4.0 / 3.0)
        XCTAssertEqual(positionSwitch.value as? String, "前置相机")
        positionSwitch.tap()
        checkSignal("rearMain", aspect: "photo", ratio: 4.0 / 3.0)
        XCTAssertEqual(positionSwitch.value as? String, "后置相机")
        for (id, ratio) in [("rearMain", 4.0 / 3.0), ("rearUltraWide", 4.0 / 3.0),
                            ("outerFront", 4.0 / 3.0), ("innerFront", 4.0 / 3.0), ("virtualFront", 4.0 / 3.0)] {
            app.buttons["camera-lens-picker"].tap()
            let button = app.buttons["duo-simulation-camera-" + id]
            wait(button)
            if !button.isHittable { app.scrollViews["duo-simulation-cameras"].swipeLeft() }
            button.tap()
            app.buttons["camera-parameter-close"].tap()
            let physical = id == "virtualFront" ? "innerFront" : id
            checkSignal(physical, aspect: "photo", ratio: ratio)
            capture(app, "duo-simulated-" + id)
        }
        XCTAssertEqual(field("mirrored"), "true")
        app.buttons["camera-lens-picker"].tap()
        let mirror = app.switches["duo-simulation-mirror"]
        wait(mirror); mirror.tap()
        app.buttons["duo-simulation-aspect-photo"].tap()
        app.buttons["camera-parameter-close"].tap()
        checkSignal("innerFront", aspect: "photo", ratio: 4.0 / 3.0)
        XCTAssertEqual(field("mirrored"), "false")
        app.buttons["camera-lens-picker"].tap()
        app.buttons["duo-simulation-aspect-video"].tap()
        app.buttons["camera-parameter-close"].tap()
        checkSignal("innerFront", aspect: "video", ratio: 16.0 / 9.0)
        capture(app, "duo-simulated-front-video-unmirrored")
        app.buttons["camera-lens-picker"].tap()
        app.buttons["duo-simulation-aspect-fullSensor"].tap()
        app.buttons["camera-parameter-close"].tap()
        checkSignal("innerFront", aspect: "fullSensor", ratio: 1)
        positionSwitch.tap()
        checkSignal("rearMain", aspect: "photo", ratio: 4.0 / 3.0)
        positionSwitch.tap()
        checkSignal("innerFront", aspect: "photo", ratio: 4.0 / 3.0)
        // Leave automatic front camera live for manual fold/rotation UI checks.
    }

    @MainActor
    func testDuoClosedSimulatedFront() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-duo-camera-simulation", "--filmsim-duo-camera", "virtualFront",
                               "--filmsim-orientation-regression"]
        configureMetalValidation(app)
        app.launch()
        wait(app.buttons["library-camera"]); app.buttons["library-camera"].tap()
        let signal = app.descendants(matching: .any).matching(identifier: "duo-camera-simulation-signal").firstMatch
        wait(signal)
        let policy = app.descendants(matching: .any).matching(identifier: "camera-orientation-policy").firstMatch
        wait(policy)
        print("FILMSIM_DUO_AWAIT_CLOSED_SIMULATION")
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let raw = policy.value as? String,
                  let state = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else { return false }
            return state["expandedDisplay"] as? Bool == false
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 60), .completed,
                       "Device Hub must close Duo after the test launch restores its pose")
        let raw = try XCTUnwrap(policy.value as? String)
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        XCTAssertEqual(state["expandedDisplay"] as? Bool, false, "Place Duo on its closed outer display")
        XCTAssertEqual(state["supportedMask"] as? Int, Int(UIInterfaceOrientationMask.portrait.rawValue))
        let value = try XCTUnwrap(signal.value as? String)
        XCTAssertTrue(value.contains("camera=outerFront;"), "Automatic front must resolve to the outer camera when closed")
        XCTAssertTrue(value.contains("aspect=photo;"))
        XCTAssertTrue(value.contains("cropOrientation=automatic;"))
        let layout = app.descendants(matching: .any).matching(identifier: "camera-layout-canvas").firstMatch.value as? String
        let expectedRatio = layout == "landscape" ? 4.0 / 3.0 : 3.0 / 4.0
        let ratioField = value.split(separator: ";").first { $0.hasPrefix("displayRatio=") }
        XCTAssertEqual(Double(ratioField?.dropFirst("displayRatio=".count) ?? "") ?? 0, expectedRatio, accuracy: 0.001)
        XCTAssertEqual(signal.frame.minX, duoCameraWindowFrame(app).minX, accuracy: 1)
        XCTAssertEqual(signal.frame.minY, duoCameraWindowFrame(app).minY, accuracy: 1)
        XCTAssertEqual(signal.frame.maxX, duoCameraWindowFrame(app).maxX, accuracy: 1)
        XCTAssertEqual(signal.frame.maxY, duoCameraWindowFrame(app).maxY, accuracy: 1)
        XCTAssertEqual(app.buttons["camera-lens-picker"].value as? String, "自动前摄")
        XCTAssertFalse(app.buttons["camera-capture"].isEnabled)
        XCTAssertEqual(app.buttons["camera-capture"].frame.width, 72, accuracy: 1)
        print("FILMSIM_DUO_CLOSED_SIMULATION signal=\(value) policy=\(raw) rect=\(signal.frame)")
        capture(app, "duo-closed-automatic-outer-front-portrait-crop")
        // Leave the virtual front camera live for a real Device Hub fold check.
    }

    @MainActor
    func testCameraGravityLandscapeLayoutAndAppAlwaysPortrait() throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-library-deletion-experiment", "FilmSimLibraryDeletionExperiment-" + UUID().uuidString]
        app.launch()
        wait(app.buttons["library-camera"])
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch.exists,
                       "Ordinary iPhone gallery must retain its existing chrome")
        XCTAssertEqual(app.navigationBars.count, 0, "Ordinary iPhone gallery must not acquire Duo navigation bars")
        XCTAssertLessThan(app.frame.width, app.frame.height)
        app.buttons["library-camera"].tap()
        wait(app.buttons["camera-close"]); wait(app.buttons["camera-mode-picker"])
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch.exists,
                       "Ordinary iPhone camera must retain its existing chrome")
        XCTAssertEqual(app.navigationBars.count, 0, "Ordinary iPhone camera must not acquire Duo navigation bars")
        assertGravityCameraGeometry(app, physical: .portrait)
        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            RunLoop.current.run(until: Date().addingTimeInterval(0.9))
            let canvas = app.descendants(matching: .any).matching(identifier: "camera-layout-canvas").firstMatch
            if canvas.exists {
                let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "landscape"), object: canvas)
                XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 8), .completed)
            }
            XCTAssertLessThan(app.frame.width, app.frame.height, "The OS interface rotated instead of keeping the entire app portrait")
            assertGravityCameraGeometry(app, physical: physical)
            capture(app, "camera-gravity-landscape-logical-layout-\(physical.rawValue)")
        }
        app.buttons["camera-close"].tap()
        wait(app.buttons["library-camera"])
        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = physical
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            XCTAssertLessThan(app.frame.width, app.frame.height, "Gallery rotated after leaving the gravity-aware camera")
        }
        capture(app, "camera-close-keeps-gallery-portrait")
    }

    @MainActor
    func testCameraEntryUnsupportedAndSettings() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = []
        app.launch()

        func openCamera() {
            let plus = app.buttons["library-add-photo"]
            let camera = app.buttons["library-camera"]
            wait(plus)
            wait(camera)
            XCTAssertFalse(app.buttons["选择"].exists, "Normal gallery header still exposes the removed Select button")
            XCTAssertFalse(app.buttons["取消"].exists, "Selection cancellation should appear only while selecting")
            XCTAssertLessThan(camera.frame.maxX, plus.frame.minX, "Camera must be immediately left of Add")
            XCTAssertEqual(camera.frame.midY, plus.frame.midY, accuracy: 2)
            print("FILMSIM_DIRECT_CAMERA_HEADER camera=\(camera.frame) plus=\(plus.frame)")
            camera.tap()
            wait(app.buttons["camera-capture"])
            let close = app.buttons["camera-close"]
            wait(close)
            XCTAssertLessThan(close.frame.minY, app.frame.height * 0.15, "Camera did not open full screen")
            XCTAssertFalse(plus.isHittable, "Gallery remained interactive over the full-screen camera")
        }

        let plus = app.buttons["library-add-photo"]
        wait(plus)
        plus.tap()
        let importHeading = app.staticTexts["添加照片"]
        wait(importHeading)
        XCTAssertTrue(app.buttons["照片图库"].exists, "Add must retain photo-library import")
        XCTAssertTrue(app.buttons["文件"].exists, "Add must retain file import")
        XCTAssertFalse(app.buttons["add-photo-camera"].exists, "Camera remains duplicated in the import menu")
        let menuCapture = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                            "拍摄", "library-camera")).firstMatch
        XCTAssertFalse(menuCapture.exists, "Import menu still contains Capture")
        capture(app, "add-menu-only-photo-library-and-files")
        let sheetHandle = app.buttons["表单控制柄"]
        wait(sheetHandle)
        sheetHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["library-camera"].isHittable && !app.buttons["照片图库"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)

        openCamera()
        let shutter = app.buttons["camera-capture"]
        XCTAssertFalse(shutter.isEnabled, "Simulator must not claim it can capture real Bayer RAW")
        wait(app.buttons["camera-mode-picker"])
        wait(app.descendants(matching: .any).matching(identifier: "camera-state-message").firstMatch)
        capture(app, "camera-simulator-unavailable-and-all-modes")

        app.buttons["camera-settings"].tap()
        let autosave = app.switches["camera-autosave-originals"]
        wait(autosave)
        let original = try XCTUnwrap(autosave.value as? String)
        capture(app, "camera-original-autosave-before-toggle")
        autosave.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let changed = original == "1" ? "0" : "1"
        let toggled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", changed), object: autosave)
        XCTAssertEqual(XCTWaiter.wait(for: [toggled], timeout: 10), .completed)
        capture(app, "camera-original-autosave-setting")
        app.buttons["完成"].tap()
        app.buttons["camera-close"].tap()
        wait(app.buttons["library-add-photo"])
        XCTAssertFalse(app.buttons["camera-capture"].exists)

        app.terminate()
        app.launch()
        openCamera()
        app.buttons["camera-settings"].tap()
        wait(autosave)
        XCTAssertEqual(autosave.value as? String, changed, "Camera original-save preference did not survive relaunch")
        autosave.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", original), object: autosave)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed,
                       "UI regression did not restore the user's previous preference")
        app.buttons["完成"].tap()
        app.buttons["camera-close"].tap()
        wait(app.buttons["library-add-photo"])
        capture(app, "camera-close-returns-to-library")
    }

    @MainActor
    func testCameraGuideSwitchesAndOverlays() throws {
        continueAfterFailure = false
        // The fixture roll and the portrait frame assertions below assume the
        // compact camera's gravity layout has settled in portrait.
        XCUIDevice.shared.orientation = .portrait
        // The camera controls experiment uses the production camera page with
        // injected control data and no AVCaptureSession. The explicit DEBUG
        // roll fixture drives the level's layout because the Simulator has no
        // motion hardware; it never substitutes for a device-motion check.
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-camera-controls-experiment",
                               "FilmSimCameraControlsExperiment-" + UUID().uuidString,
                               "--filmsim-camera-level-fixture", "2.5"]
        app.launch()
        let state = app.descendants(matching: .any).matching(identifier: "camera-controls-state").firstMatch
        wait(state)
        try waitCameraControls(app, "guide-switches-ready") { $0.ready }

        let gridOverlay = app.descendants(matching: .any).matching(identifier: "camera-grid-overlay").firstMatch
        let levelIndicator = app.descendants(matching: .any).matching(identifier: "camera-level-indicator").firstMatch
        let liveHistogram = app.descendants(matching: .any).matching(identifier: "camera-live-histogram").firstMatch

        func setGuideSwitches(on: Bool, capture name: String? = nil) {
            wait(app.buttons["camera-settings"])
            app.buttons["camera-settings"].tap()
            for identifier in ["camera-shows-grid", "camera-shows-level", "camera-shows-histogram"] {
                let toggle = app.switches[identifier]
                wait(toggle)
                for _ in 0..<3 where !toggle.isHittable { app.swipeUp() }
                XCTAssertTrue(toggle.isHittable, "Camera guide switch \(identifier) is not reachable")
                let expected = on ? "1" : "0"
                if toggle.value as? String != expected {
                    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
                }
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected),
                                                        object: toggle)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed,
                               "Camera guide switch \(identifier) did not reach \(expected)")
            }
            if let name { capture(app, name) }
            app.buttons["完成"].tap()
        }

        setGuideSwitches(on: true, capture: "camera-guide-settings")
        wait(gridOverlay)
        wait(levelIndicator)
        wait(liveHistogram)
        XCTAssertEqual(levelIndicator.value as? String, "+2.5°",
                       "The level guide did not use the injected horizon roll")
        XCTAssertEqual(liveHistogram.value as? String, "正在计算",
                       "The injected controls experiment must not invent live histogram samples")
        let preview = app.descendants(matching: .any).matching(identifier: "camera-preview-region").firstMatch
        wait(preview)
        XCTAssertEqual(gridOverlay.frame.minX, preview.frame.minX, accuracy: 1,
                       "Grid did not cover the live preview rectangle")
        XCTAssertEqual(gridOverlay.frame.minY, preview.frame.minY, accuracy: 1,
                       "Grid did not cover the live preview rectangle")
        XCTAssertEqual(gridOverlay.frame.width, preview.frame.width, accuracy: 1,
                       "Grid did not cover the live preview rectangle")
        XCTAssertEqual(gridOverlay.frame.height, preview.frame.height, accuracy: 1,
                       "Grid did not cover the live preview rectangle")
        XCTAssertTrue(preview.frame.contains(liveHistogram.frame),
                      "Histogram was not fully inside the live preview rectangle")
        XCTAssertEqual(liveHistogram.frame.maxX, preview.frame.maxX - 12, accuracy: 2,
                       "Histogram did not sit inside the preview corner")
        XCTAssertEqual(liveHistogram.frame.minY, preview.frame.minY + 12, accuracy: 2,
                       "Histogram did not sit inside the preview corner")
        capture(app, "camera-guides-grid-level-and-histogram")

        setGuideSwitches(on: false)
        XCTAssertTrue(gridOverlay.waitForNonExistence(timeout: 10), "Grid remained after switching it off")
        XCTAssertTrue(liveHistogram.waitForNonExistence(timeout: 10), "Histogram remained after switching it off")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "camera-level-indicator").firstMatch.exists,
                       "Level guide remained after switching it off")
        capture(app, "camera-guides-off")

        // The app settings and the camera settings share one record. Verify
        // that a change in the library settings is visible in camera settings.
        let library = XCUIApplication(bundleIdentifier: bundleIdentifier)
        library.launchArguments = []
        library.launch()
        wait(library.buttons["library-settings"])
        // A normal launch briefly covers the library with the splash curtain;
        // a tap during the handoff reaches that curtain instead of the gear.
        XCTAssertTrue(library.descendants(matching: .any)["splash-screen"].waitForNonExistence(timeout: 10),
                      "Launch splash did not clear before the settings tap")
        library.buttons["library-settings"].tap()
        let settingsRoot = library.staticTexts["设置"]
        wait(settingsRoot)
        let captureSettingsRow = library.buttons["settings-camera"]
        wait(captureSettingsRow)
        XCTAssertFalse(library.switches["settings-shows-grid"].exists,
                       "Generic settings root must not expose camera guide switches directly")
        capture(library, "app-settings-root")
        captureSettingsRow.tap()
        let appGrid = library.switches["settings-shows-grid"]
        wait(appGrid)
        for _ in 0..<3 where !appGrid.isHittable { library.swipeUp() }
        if appGrid.value as? String != "1" {
            appGrid.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        }
        let appGridOn = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: appGrid)
        XCTAssertEqual(XCTWaiter.wait(for: [appGridOn], timeout: 10), .completed,
                       "App settings did not enable the grid guide")
        capture(library, "app-guide-settings")
        func closeAppSettings() {
            let done = library.buttons["完成"].firstMatch
            if done.exists && done.isHittable {
                done.tap()
            } else {
                library.navigationBars.buttons.element(boundBy: 0).tap()
                wait(done)
                done.tap()
            }
            XCTAssertTrue(settingsRoot.waitForNonExistence(timeout: 10), "Settings did not close")
        }
        closeAppSettings()
        wait(library.buttons["library-camera"])
        library.buttons["library-camera"].tap()
        wait(library.buttons["camera-settings"])
        library.buttons["camera-settings"].tap()
        let cameraGrid = library.switches["camera-shows-grid"]
        wait(cameraGrid)
        XCTAssertEqual(cameraGrid.value as? String, "1",
                       "Camera settings did not read the grid switch written by app settings")
        cameraGrid.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        let cameraGridOff = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "0"),
                                                      object: cameraGrid)
        XCTAssertEqual(XCTWaiter.wait(for: [cameraGridOff], timeout: 10), .completed)
        library.buttons["完成"].tap()
        library.buttons["camera-close"].tap()
        library.buttons["library-settings"].tap()
        wait(captureSettingsRow)
        captureSettingsRow.tap()
        wait(appGrid)
        XCTAssertEqual(appGrid.value as? String, "0",
                       "App settings did not read the grid switch restored from camera settings")
        closeAppSettings()
        library.terminate()
    }

    @MainActor
    func testCapturedDNGNativePhotosOriginalSave() throws {
        try capturedDNGPhotosWorkflow(expectsDenied: false)
    }

    @MainActor
    func testCapturedDNGPhotosDeniedStillEdits() throws {
        try capturedDNGPhotosWorkflow(expectsDenied: true)
    }

    @MainActor
    private func capturedDNGPhotosWorkflow(expectsDenied: Bool) throws {
        continueAfterFailure = false
        let prefix = "FilmSimExportExperiment-"
        let suffix = experimentName.hasPrefix(prefix) ? String(experimentName.dropFirst(prefix.count)) : experimentName
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-capture-experiment", "FilmSimCaptureExperiment-" + suffix,
                               "--capture-save-original-to-photos"]
        if expectsDenied { app.launchArguments.append("--capture-expect-photos-denied") }
        app.launch()
        let initial = try waitCameraWorkflow(app, "native-photos-capture-ready") { $0.ready }
        XCTAssertTrue(initial.photoIDs.isEmpty, "Use a fresh named fixture directory for every Photos workflow")
        let id = try XCTUnwrap(initial.captureID)
        app.buttons["capture-workflow-handoff"].tap()
        let expectedStatus = expectsDenied ? "failed" : "saved"
        let completed = try waitCameraWorkflow(app, "native-photos-result-editor-retained") {
            $0.acceptedPhotoID == id && $0.selectedID == id && $0.previewReady && $0.photoSaveStatus == expectedStatus
        }
        XCTAssertEqual(completed.photoIDs, [id])
        wait(app.buttons["返回图库"])
        app.buttons["editor-more-options"].tap()
        let saveStatus = app.buttons["editor-capture-original-status"]
        wait(saveStatus)
        saveStatus.tap()
        let status = app.descendants(matching: .any).matching(identifier: "capture-original-save-status").firstMatch
        wait(status)
        XCTAssertEqual(status.label, expectsDenied ? "原片未保存到系统相册" : "原片已保存到系统相册")
        if expectsDenied {
            XCTAssertTrue(app.buttons["capture-original-retry"].exists, "Denied Photos access must leave a retry route")
        }
        capture(app, expectsDenied ? "capture-photos-denied-local-original-kept" : "capture-native-photos-original-saved")
        app.buttons["完成"].tap()
        let version = try cameraWorkflowState(app).auditVersion
        app.buttons["capture-workflow-audit"].tap()
        let audited = try waitCameraWorkflow(app, "native-photos-raw-byte-audit") {
            $0.auditVersion > version && $0.audit?.passed == true
        }
        let audit = try XCTUnwrap(audited.audit)
        XCTAssertTrue(audit.fixtureIntact && audit.internalOriginalMatches && audit.protectedLibraryIntact)
        XCTAssertTrue(audit.isRAW && audit.nativeDimensionsMatch && audit.thumbnailExists && audit.previewReady)
        XCTAssertEqual(audit.photoSaveStatus, expectedStatus)
        if expectsDenied {
            XCTAssertNil(audit.nativePhotosAssetID)
            XCTAssertNil(audit.nativePhotosOriginalMatches)
        } else {
            XCTAssertNotNil(audit.nativePhotosAssetID)
            XCTAssertEqual(audit.nativePhotosOriginalMatches, true, "PhotoKit original resource differs from captured DNG")
        }
        capture(app, expectsDenied ? "capture-photos-denied-editor-still-ready" : "capture-native-photos-byte-exact-dng")
    }

    @MainActor
    func testFilmExposureHelpKeepsEditAndPreview() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = editor(previewToolsRegression: true)
        _ = try waitForLifecyclePreview(app)
        app.buttons["输入"].tap()
        let exposure = app.sliders["胶片曝光补偿"]
        wait(exposure)
        let original = try XCTUnwrap(numbers(exposure.value).first)
        let viewport = try viewportSnapshot(app)
        let before = try waitForLifecyclePreview(app)
        let help = app.buttons["胶片曝光补偿说明"]
        wait(help)
        help.tap()
        let text = app.staticTexts["adjustment-help-text"]
        wait(text)
        XCTAssertTrue(text.label.contains("+1 EV"))
        XCTAssertTrue(text.label.contains("−1 EV"))
        XCTAssertTrue(text.label.contains("使用相纸印相时"))
        XCTAssertTrue(text.label.contains("优先使用“显影前 → 印相 → 印相曝光”"))
        XCTAssertTrue(text.label.contains("显影后 → 光线 → 曝光"))
        XCTAssertTrue(text.label.contains("反转片直扫"))
        capture(app, "film-exposure-compensation-explanation")
        let close = app.buttons["关闭说明"]
        wait(close)
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 5))
        XCTAssertEqual(try XCTUnwrap(numbers(exposure.value).first), original, accuracy: 0.001)
        let after = try viewportSnapshot(app)
        XCTAssertEqual(after.coordinatorID, viewport.coordinatorID)
        XCTAssertEqual(after.viewportWidth, viewport.viewportWidth, accuracy: 0.5)
        XCTAssertEqual(after.viewportHeight, viewport.viewportHeight, accuracy: 0.5)
        XCTAssertEqual(after.scale, viewport.scale, accuracy: 0.001)
        try assertNoDevelopment(app, since: before, "exposure-explanation-only")
        XCTAssertFalse(app.buttons["撤销调整"].isEnabled, "Explanation must not create an edit")
    }

    @MainActor
    func testEditorStageSwitchKeepsPhotoFrameAndZoom() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor(previewToolsRegression: true)
        _ = try waitForLifecyclePreview(app)
        let window = app.windows.firstMatch
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(window); wait(canvas)
        XCTAssertLessThan(window.frame.width, window.frame.height, "Run this gate on a compact portrait iPhone")
        canvas.doubleTap()
        _ = try waitForViewport(app, "stage-switch-photo-zoomed") { $0.scale > 2 }
        let centre = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        centre.press(forDuration: 0.08, thenDragTo: centre.withOffset(CGVector(dx: -45, dy: 16)))
        let viewport = try waitForViewport(app, "stage-switch-photo-panned") { abs($0.offsetX) > 10 }
        let frame = canvas.frame
        let before = try waitForLifecyclePreview(app)
        capture(app, "stage-switch-initial-photo-frame")

        func assertViewingPosition(_ label: String) throws {
            let currentFrame = canvas.frame
            print("FILMSIM_STAGE_FRAME \(label) reference=\(frame) actual=\(currentFrame)")
            XCTAssertEqual(currentFrame.minX, frame.minX, accuracy: 0.5, label)
            XCTAssertEqual(currentFrame.minY, frame.minY, accuracy: 0.5, label)
            XCTAssertEqual(currentFrame.width, frame.width, accuracy: 0.5, label)
            XCTAssertEqual(currentFrame.height, frame.height, accuracy: 0.5, label)
            let current = try viewportSnapshot(app)
            XCTAssertEqual(current.coordinatorID, viewport.coordinatorID, label)
            XCTAssertEqual(current.scale, viewport.scale, accuracy: 0.001, label)
            XCTAssertEqual(current.offsetX, viewport.offsetX, accuracy: 0.5, label)
            XCTAssertEqual(current.offsetY, viewport.offsetY, accuracy: 0.5, label)
            try assertNoDevelopment(app, since: before, label)
        }

        for stage in ["显影后", "显影前", "显影后", "显影前"] {
            app.buttons[stage].tap()
            _ = try waitEditorPresentation(app, "stage-switch-\(stage)") { $0.stage == stage }
            try assertViewingPosition(stage)
            XCTAssertTrue(app.buttons[stage].isSelected, "Selected stage must expose its selected state")
            let other = stage == "显影前" ? "显影后" : "显影前"
            XCTAssertFalse(app.buttons[other].isSelected)
            XCTAssertEqual(app.buttons[stage].frame.height, app.buttons[other].frame.height, accuracy: 0.5)
        }
        app.buttons["输入"].tap()
        _ = try waitEditorPresentation(app, "stage-switch-current-input") { $0.tool == "input" }
        try assertViewingPosition("select-input")
        app.buttons["显影前"].tap()
        let selected = try editorPresentation(app)
        XCTAssertEqual(selected.tool, "input", "Tapping the selected stage must preserve its current tool")
        try assertViewingPosition("reselect-development")
        capture(app, "stage-switch-photo-frame-and-viewing-position-retained")
    }

    private struct DuoSystemToolbarState: Decodable {
        let usesSystemBars: Bool
        let edge: String
    }

    @MainActor
    private func waitForExpectedDuoBarEdge(_ app: XCUIApplication) throws {
        guard let expected = ProcessInfo.processInfo.environment["FILMSIM_DUO_EXPECTED_EDGE"], !expected.isEmpty else { return }
        XCTAssertTrue(["leading", "trailing", "horizontal"].contains(expected), "Invalid expected Duo toolbar edge: \(expected)")
        let probe = app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch
        let initial = probe.exists ? (probe.value as? String ?? "unavailable") : "missing"
        print("FILMSIM_DUO_AWAIT_EDGE expected=\(expected) actual=\(initial)")
        var lastObserved = initial
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard probe.exists, let raw = probe.value as? String,
                  let state = try? JSONDecoder().decode(DuoSystemToolbarState.self, from: Data(raw.utf8)) else { return false }
            if raw != lastObserved {
                print("FILMSIM_DUO_AWAIT_EDGE expected=\(expected) actual=\(raw)")
                lastObserved = raw
            }
            return state.usesSystemBars && state.edge == expected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed,
                       "Device Hub must place Duo at the requested toolbar edge before geometry assertions")
        let raw = try XCTUnwrap(probe.value as? String, "Missing Duo toolbar state after pose wait")
        let state = try JSONDecoder().decode(DuoSystemToolbarState.self, from: Data(raw.utf8))
        XCTAssertTrue(state.usesSystemBars)
        XCTAssertEqual(state.edge, expected)
        print("FILMSIM_DUO_EXPECTED_EDGE expected=\(expected) actual=\(raw)")
    }

    @MainActor
    private func nativeToolbarButton(_ app: XCUIApplication, identifier: String, label: String) -> XCUIElement? {
        let predicate = NSPredicate(format: "identifier == %@ OR label == %@", identifier, label)
        let navigation = app.navigationBars.descendants(matching: .button).matching(predicate).firstMatch
        if navigation.exists { return navigation }
        let toolbar = app.toolbars.descendants(matching: .button).matching(predicate).firstMatch
        return toolbar.exists ? toolbar : nil
    }

    @MainActor
    private func assertDuoNativeBarActions(_ app: XCUIApplication,
                                         actions: [(identifier: String, label: String)],
                                         _ name: String,
                                         allowDisabledActions: Set<String> = []) throws {
        try waitForExpectedDuoBarEdge(app)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (app.navigationBars.count > 0 || app.toolbars.count > 0) && actions.allSatisfy {
                guard let button = self.nativeToolbarButton(app, identifier: $0.identifier, label: $0.label) else { return false }
                return button.isHittable || (allowDisabledActions.contains($0.identifier) && !button.isEnabled)
            }
        }, object: nil)
        // The buttons are custom-drawn inside the real navigation bar, with
        // the system glass hidden and the vertical axis preferred.
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed,
                       "\(name): actions must be usable descendants of native navigation/tool bars")
        let buttons = try actions.map {
            try XCTUnwrap(nativeToolbarButton(app, identifier: $0.identifier, label: $0.label),
                          "\(name): missing native bar action \($0.label)")
        }
        let window = app.windows.firstMatch.frame
        let sideTolerance = min(140, max(80, min(window.width, window.height) * 0.22))
        let topTolerance = min(180, max(120, window.height * 0.20))
        for (action, button) in zip(actions, buttons) {
            XCTAssertTrue(button.isHittable || (allowDisabledActions.contains(action.identifier) && !button.isEnabled),
                          "\(name): native action is not hittable: \(button.label)")
            XCTAssertGreaterThan(button.frame.width, 0, "\(name): native action has no visible width: \(button.label)")
            XCTAssertGreaterThan(button.frame.height, 0, "\(name): native action has no visible height: \(button.label)")
            XCTAssertTrue(window.insetBy(dx: -2, dy: -2).contains(button.frame),
                          "\(name): native action lies outside the actual app window")
        }
        let nearLeading = buttons.allSatisfy { abs($0.frame.midX - window.minX) <= sideTolerance }
        let nearTrailing = buttons.allSatisfy { abs(window.maxX - $0.frame.midX) <= sideTolerance }
        let nearTop = buttons.allSatisfy { abs($0.frame.midY - window.minY) <= topTolerance }
        XCTAssertTrue(nearLeading || nearTrailing || nearTop,
                      "\(name): system actions must stay near an outer window edge")

        let probe = app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch
        wait(probe)
        let raw = try XCTUnwrap(probe.value as? String)
        let state = try JSONDecoder().decode(DuoSystemToolbarState.self, from: Data(raw.utf8))
        XCTAssertTrue(state.usesSystemBars, "Run this gate on an iPhone Duo")
        switch state.edge {
        case "leading":
            XCTAssertTrue(nearLeading, "\(name): actions ignored the system's leading vertical edge")
            if let first = buttons.first {
                for button in buttons.dropFirst() {
                    XCTAssertEqual(button.frame.midX, first.frame.midX, accuracy: 24,
                                   "\(name): vertical bar actions must share their column")
                }
            }
        case "trailing":
            XCTAssertTrue(nearTrailing, "\(name): actions ignored the system's trailing vertical edge")
            if let first = buttons.first {
                for button in buttons.dropFirst() {
                    XCTAssertEqual(button.frame.midX, first.frame.midX, accuracy: 24,
                                   "\(name): vertical bar actions must share their column")
                }
            }
        case "horizontal":
            XCTAssertTrue(nearTop, "\(name): horizontal navigation actions must stay at the top")
            if let first = buttons.first {
                for button in buttons.dropFirst() {
                    XCTAssertEqual(button.frame.midY, first.frame.midY, accuracy: 16,
                                   "\(name): horizontal bar actions must share their row")
                }
            }
        default:
            XCTFail("\(name): unexpected system toolbar edge \(state.edge)")
        }
        print("FILMSIM_DUO_SYSTEM_BARS \(name) window=\(window) state=\(raw) actions=\(buttons.map { "\($0.label)=\($0.frame)" })")
    }

    @MainActor
    func testDuoSystemEditorBarsFollowSystemEdge() throws {
        continueAfterFailure = false
        // Device Hub selects the current inner/outer display and physical pose.
        let app = editor(previewToolsRegression: true)
        let before = try waitForLifecyclePreview(app)
        let viewport = try viewportSnapshot(app)
        try assertDuoNativeBarActions(app, actions: [
            ("返回图库", "返回图库"), ("导出当前照片", "导出当前照片")
        ], "editor")
        capture(app, "duo-system-editor-actions-current-pose")
        _ = openExport(app)
        let cancel = app.buttons["取消"].firstMatch
        wait(cancel); cancel.tap()
        let quality = app.sliders["图像质量"]
        XCTAssertTrue(quality.waitForNonExistence(timeout: 10), "Export options did not close")
        try assertDuoNativeBarActions(app, actions: [
            ("返回图库", "返回图库"), ("导出当前照片", "导出当前照片")
        ], "editor-returned-from-export")
        let after = try viewportSnapshot(app)
        XCTAssertEqual(after.coordinatorID, viewport.coordinatorID)
        XCTAssertEqual(after.scale, viewport.scale, accuracy: 0.001)
        XCTAssertEqual(after.viewportWidth, viewport.viewportWidth, accuracy: 1)
        XCTAssertEqual(after.viewportHeight, viewport.viewportHeight, accuracy: 1)
        try assertNoDevelopment(app, since: before, "system-bar-export-options-only")
    }

    @MainActor
    func testDuoSystemLibraryActions() throws {
        continueAfterFailure = false
        let name = "FilmSimLibraryDeletionExperiment-SystemBars-" + UUID().uuidString
        let app = libraryDeletionExperiment(name, orientationRegression: true)
        wait(app.staticTexts["library-deletion-experiment-ready"], timeout: 60)
        let initial = try waitDeletionState(app, "system-bars-isolated-library-ready") {
            $0.ready && !$0.busy && $0.liveIDs.count == 3
        }
        XCTAssertTrue(initial.audit?.defaultLibraryIntact == true)
        let actions = [(identifier: "library-add-photo", label: "添加照片"),
                       (identifier: "library-camera", label: "拍摄"),
                       (identifier: "library-settings", label: "设置")]
        try assertDuoNativeBarActions(app, actions: actions, "library")
        for action in actions {
            XCTAssertEqual(app.buttons.matching(identifier: action.identifier).count, 1,
                           "The gallery must expose only one \(action.label) button")
        }
        capture(app, "duo-system-library-actions-current-pose")

        app.buttons["library-settings"].tap()
        let settingsRoot = app.staticTexts["设置"]
        wait(settingsRoot)
        let captureSettings = app.buttons["settings-camera"]
        wait(captureSettings); captureSettings.tap()
        let settings = app.switches["settings-auto-save-originals"]
        wait(settings)
        let done = app.buttons["完成"].firstMatch
        if done.exists && done.isHittable {
            done.tap()
        } else {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            wait(done)
            done.tap()
        }
        XCTAssertTrue(settingsRoot.waitForNonExistence(timeout: 10), "Settings did not close")
        try assertDuoNativeBarActions(app, actions: actions, "library-returned-from-settings")

        app.buttons["library-camera"].tap()
        let close = app.buttons["camera-close"]
        wait(close)
        // The helper uses native axes for a genuinely wide inner display and
        // retains gravity geometry when the outer display stays portrait.
        assertDuoCameraErgonomicLayout(app, backgroundSystemBars: true)
        close.tap()
        wait(app.buttons["library-add-photo"])
        try assertDuoNativeBarActions(app, actions: actions, "library-returned-from-camera")

        let first = try XCTUnwrap(initial.records.first)
        let photo = app.buttons["library-photo-" + first.id]
        wait(photo); photo.press(forDuration: 1)
        let select = app.buttons["选择照片"]
        wait(select); select.tap()
        _ = try waitDeletionState(app, "system-bars-context-selects-one-photo") {
            $0.isSelecting && $0.pickedIDs == [first.id]
        }
        for action in actions {
            XCTAssertFalse(app.buttons[action.identifier].exists, "Gallery actions must be hidden during selection")
        }
        let selectAll = app.buttons["全选"]
        wait(selectAll); selectAll.tap()
        let selected = try waitDeletionState(app, "system-bars-select-all") {
            $0.isSelecting && $0.pickedIDs.count == 3
        }
        XCTAssertEqual(selected.pickedIDs, initial.liveIDs)
        let cancelSelection = app.buttons["取消"]
        wait(cancelSelection); cancelSelection.tap()
        let cleared = try waitDeletionState(app, "system-bars-cancels-selection") {
            !$0.isSelecting && $0.pickedIDs.isEmpty
        }
        XCTAssertEqual(cleared.liveIDs, initial.liveIDs)
        try assertDuoNativeBarActions(app, actions: actions, "library-returned-from-selection")
        _ = try auditDeletionState(app, expectedIDs: initial.liveIDs, "system-bars-navigation-keeps-library-intact")
        capture(app, "duo-system-library-actions-after-return")

        app.buttons["library-add-photo"].tap()
        wait(app.buttons["照片图库"])
        XCTAssertTrue(app.buttons["文件"].isHittable)
    }

    @MainActor
    func testPhoneLibraryActionsStayInCustomHeader() {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-library-deletion-experiment",
                               "FilmSimLibraryDeletionExperiment-PhoneHeader-" + UUID().uuidString]
        app.launch()
        wait(app.staticTexts["library-deletion-experiment-ready"], timeout: 60)

        let add = app.buttons["library-add-photo"]
        let camera = app.buttons["library-camera"]
        let settings = app.buttons["library-settings"]
        for button in [add, camera, settings] {
            wait(button)
            XCTAssertTrue(button.isHittable)
        }
        XCTAssertEqual(app.navigationBars.count, 0)
        for button in [add, camera, settings] {
            XCTAssertNil(nativeToolbarButton(app, identifier: button.identifier, label: button.label))
        }
        XCTAssertLessThan(add.frame.maxX, camera.frame.minX)
        XCTAssertLessThan(camera.frame.maxX, settings.frame.minX)
        XCTAssertEqual(add.frame.midY, camera.frame.midY, accuracy: 2)
        XCTAssertEqual(camera.frame.midY, settings.frame.midY, accuracy: 2)
        XCTAssertEqual(app.staticTexts["FilmSim"].frame.midY, add.frame.midY, accuracy: 2)
        print("FILMSIM_PHONE_LIBRARY_HEADER add=\(add.frame) camera=\(camera.frame) settings=\(settings.frame)")
        capture(app, "phone-gallery-custom-header")
    }

    @MainActor
    func testDuoSystemBackReturnsToLibrary() throws {
        continueAfterFailure = false
        let app = libraryDeletionExperiment("FilmSimLibraryDeletionExperiment-SystemBack-" + UUID().uuidString)
        wait(app.staticTexts["library-deletion-experiment-ready"], timeout: 60)
        let initial = try waitDeletionState(app, "system-back-library-ready") { $0.ready && !$0.busy && $0.liveIDs.count == 3 }
        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-")).firstMatch
        wait(photo); photo.tap()
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(canvas)
        try assertDuoNativeBarActions(app, actions: [("返回图库", "返回图库"), ("导出当前照片", "导出当前照片")], "real-library-editor")
        let back = try XCTUnwrap(nativeToolbarButton(app, identifier: "返回图库", label: "返回图库"))
        back.tap()
        wait(app.buttons["library-add-photo"])
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10), "Native Back did not leave the editor")
        try assertDuoNativeBarActions(app, actions: [("library-camera", "拍摄"), ("library-add-photo", "添加照片")], "real-back-returned-to-library")
        _ = try auditDeletionState(app, expectedIDs: initial.liveIDs, "native-back-keeps-library-intact")
        capture(app, "duo-native-back-returned-to-library")
    }

    private struct InterfaceOrientationPolicySnapshot: Decodable {
        let expandedDisplay: Bool
        let hingeStatus: Int
        let supportedMask: UInt
        let interfaceOrientation: Int
        let windowFrame: [Double]
        let declaredOrientations: [String]
    }

    @MainActor
    private func interfaceOrientationPolicy(_ app: XCUIApplication) throws -> InterfaceOrientationPolicySnapshot {
        let probe = app.descendants(matching: .any).matching(identifier: "interface-orientation-policy").firstMatch
        wait(probe)
        let value = try XCTUnwrap(probe.value as? String)
        print("FILMSIM_INTERFACE_POLICY \(value)")
        return try JSONDecoder().decode(InterfaceOrientationPolicySnapshot.self, from: Data(value.utf8))
    }

    @MainActor
    func testDuoExpandedEditorUsesWindowAxesAndFold() throws {
        continueAfterFailure = false
        struct Division: Decodable { let frame: [Double]; let active: Bool }
        struct Layout: Decodable { let contentFrame: [Double]; let divisions: [Division]; let expandedDisplay: Bool }
        let app = editor(previewToolsRegression: true)
        _ = try waitForLifecyclePreview(app)
        try waitForExpectedDuoBarEdge(app)
        let policy = try interfaceOrientationPolicy(app)
        XCTAssertTrue(policy.expandedDisplay, "Open Duo in Device Hub before this gate")
        XCTAssertEqual(policy.supportedMask, UIInterfaceOrientationMask([.portrait, .landscapeLeft, .landscapeRight]).rawValue,
                       "Expanded display must permit both landscape directions")
        XCTAssertTrue(policy.declaredOrientations.contains("UIInterfaceOrientationLandscapeLeft"))
        XCTAssertTrue(policy.declaredOrientations.contains("UIInterfaceOrientationLandscapeRight"))
        let presentation = try editorPresentation(app)
        XCTAssertFalse(presentation.fullScreen, "Expanded display must keep editing controls")
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        let controls = app.buttons["显影前"]
        wait(canvas); wait(controls)
        XCTAssertTrue(controls.isHittable)
        let probe = app.descendants(matching: .any).matching(identifier: "editor-pane-layout-state").firstMatch
        let raw = try XCTUnwrap(probe.value as? String)
        let layout = try JSONDecoder().decode(Layout.self, from: Data(raw.utf8))
        XCTAssertTrue(layout.expandedDisplay)
        let fold = try XCTUnwrap(layout.divisions.first)
        let window = app.windows.firstMatch.frame
        if window.width > window.height {
            XCTAssertGreaterThan(fold.frame[3], fold.frame[2])
            XCTAssertEqual(canvas.frame.maxX + 12, layout.contentFrame[0] + fold.frame[0], accuracy: 1)
            XCTAssertEqual(controls.frame.minX, layout.contentFrame[0] + fold.frame[0] + fold.frame[2], accuracy: 1)
        } else {
            XCTAssertGreaterThan(fold.frame[2], fold.frame[3])
            XCTAssertEqual(canvas.frame.maxY + 45, layout.contentFrame[1] + fold.frame[1], accuracy: 1)
            XCTAssertEqual(controls.frame.minY, layout.contentFrame[1] + fold.frame[1] + fold.frame[3], accuracy: 1)
        }
        print("FILMSIM_DUO_NATIVE_LAYOUT window=\(window) canvas=\(canvas.frame) controls=\(controls.frame) raw=\(raw)")
        capture(app, window.width > window.height ? "duo-native-wide-editor" : "duo-native-tall-editor")
    }

    @MainActor
    func testDuoEditorSplitFollowsPhysicalFold() throws {
        continueAfterFailure = false
        struct Division: Decodable { let frame: [Double]; let active: Bool }
        struct Layout: Decodable { let contentFrame: [Double]; let divisions: [Division]; let layoutOrientation: Int }
        let app = editor(previewToolsRegression: true)
        let window = app.windows.firstMatch
        let probe = app.descendants(matching: .any).matching(identifier: "editor-pane-layout-state").firstMatch
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(window); wait(probe); wait(canvas)
        let before = try waitForLifecyclePreview(app)
        let initialViewport = try viewportSnapshot(app)
        func layout() throws -> Layout {
            let value = try XCTUnwrap(probe.value as? String)
            return try JSONDecoder().decode(Layout.self, from: Data(value.utf8))
        }
        // Select the pose in Device Hub before this gate. Its display does not
        // reliably follow XCUIDevice orientation requests on this simulator.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard window.frame.width > window.frame.height, let state = try? layout() else { return false }
            return state.divisions.contains { !$0.active && $0.frame.count == 4 && $0.frame[3] > $0.frame[2] }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, "Run this gate on a fully open Duo with a vertical fold")
        let state = try layout()
        let fold = try XCTUnwrap(state.divisions.first { !$0.active && $0.frame[3] > $0.frame[2] })
        // The inactive fold can retain avoidance margins in its frame.
        // Use the reported edges without assuming that frame has zero area.
        let foldStart = state.contentFrame[0] + fold.frame[0]
        let foldEnd = foldStart + fold.frame[2]
        let controlStart = app.buttons["显影前"].frame.minX
        print("FILMSIM_DUO_FOLD physical=\(state.layoutOrientation) raw=\(fold.frame) content=\(state.contentFrame) canvas=\(canvas.frame) controls=\(controlStart)")
        capture(app, "duo-flat-physical-fold-\(state.layoutOrientation)")
        // The visible Metal view is inset 12pt within its canvas pane.
        // Compare with the actual system fold, not the safe-window centre.
        XCTAssertEqual(canvas.frame.maxX + 12, foldStart, accuracy: 1, "Photo pane must end at the physical fold")
        XCTAssertEqual(controlStart, foldEnd, accuracy: 1, "Tools must start at the physical fold")
        canvas.doubleTap()
        let zoomed = try waitForViewport(app, "fold-aligned-photo-remains-interactive") { $0.scale > 2 }
        XCTAssertEqual(zoomed.coordinatorID, initialViewport.coordinatorID)
        try assertNoDevelopment(app, since: before, "fold-aligned-photo-zoom-only")
    }

    @MainActor
    func testWideEditorKeepsPhotoAndToolsVisible() throws {
        continueAfterFailure = false
        let app = editor(previewToolsRegression: true)
        let window = app.windows.firstMatch
        wait(window)
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.frame.width > window.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 15), .completed,
                       "Open Duo did not present its landscape app window")
        _ = try waitForLifecyclePreview(app)
        expectLabel(app.staticTexts["film-selected-stock"], "Kodak Portra 400")
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        let input = app.buttons["输入"]
        wait(canvas); wait(input)
        capture(app, "wide-editor-photo-and-film-tools")
        XCTAssertGreaterThan(window.frame.width, window.frame.height, "Run this gate on an open Duo in landscape")
        XCTAssertLessThanOrEqual(canvas.frame.maxX, input.frame.minX + 1, "Wide editor tools must sit beside the photo")
        XCTAssertGreaterThan(canvas.frame.height, window.frame.height * 0.55, "Bottom tools still squeeze the wide photo")

        input.tap()
        let exposure = app.sliders["胶片曝光补偿"]
        wait(exposure)
        XCTAssertTrue(exposure.isHittable, "The actual input slider is clipped or covered")
        XCTAssertTrue(window.frame.insetBy(dx: -1, dy: -1).contains(exposure.frame))
        let original = try XCTUnwrap(numbers(exposure.value).first)
        drag(exposure, from: original, to: original + 1.25, range: -8...8)
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs((self.numbers(exposure.value).first ?? original) - original) > 0.5
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed, "Wide editor slider did not change the real edit")
        _ = try waitForLifecyclePreview(app)
        let undo = app.buttons["撤销调整"]
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs((self.numbers(exposure.value).first ?? .infinity) - original) < 0.02
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 10), .completed, "Undo did not restore input exposure")
        _ = try waitForLifecyclePreview(app)
        let viewport = try viewportSnapshot(app)
        XCTAssertGreaterThan(viewport.imageWidth, 0); XCTAssertGreaterThan(viewport.imageHeight, 0)
        XCTAssertLessThanOrEqual(canvas.frame.maxX, exposure.frame.minX + 1)

        // Inspect the drawable itself: a retained texture alone cannot prove
        // the resized Metal surface is showing the controlled photo fixture.
        let image = try XCTUnwrap(canvas.screenshot().image.cgImage)
        var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
        let decoded = pixels.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: 32, height: 32,
                bitsPerComponent: 8, bytesPerRow: 32 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32)); return true
        }
        XCTAssertTrue(decoded)
        let luminances = stride(from: 0, to: pixels.count, by: 4).map {
            (Double(pixels[$0]) + Double(pixels[$0 + 1]) + Double(pixels[$0 + 2])) / (255 * 3)
        }
        XCTAssertGreaterThan(Double(luminances.filter { $0 > 0.075 }.count) / Double(luminances.count), 0.1,
                             "Wide Metal canvas is blank or black")
        XCTAssertGreaterThan((luminances.max() ?? 0) - (luminances.min() ?? 0), 0.08,
                             "Wide Metal canvas has no visible photo content")
        capture(app, "wide-editor-input-adjusted-and-undone")
        canvas.doubleTap()
        _ = try waitForViewport(app, "wide-canvas-double-tap-zooms-photo") { $0.scale > 2 }
        capture(app, "wide-editor-photo-zoomed")
    }

    @MainActor
    func testFilmLibrarySearchSelectAndUndo() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = filmEditor()
        let selected = app.staticTexts["film-selected-stock"]
        expectLabel(selected, "Kodak Portra 400")
        capture(app, "film-picker-inline-colour")

        let open = app.buttons["film-library-open"]
        wait(open)
        open.tap()
        let count = app.staticTexts["film-library-result-count"]
        expectLabel(count, "25 款胶卷")
        capture(app, "film-library-all-presets")
        let search = app.searchFields["搜索胶卷、品牌或型号"]
        wait(search)
        search.tap()
        // The order differs from the catalogue name; all terms must match.
        search.typeText("800 portra")
        expectLabel(count, "3 款胶卷")
        capture(app, "film-library-reversed-search")
        if app.keyboards.buttons["搜索"].exists { app.keyboards.buttons["搜索"].tap() }
        else if app.keyboards.buttons["Search"].exists { app.keyboards.buttons["Search"].tap() }
        else { search.typeText("\n") }

        let pushed = app.buttons["film-library-kodak_portra_800_push2"]
        wait(pushed)
        let filmList = app.scrollViews["film-library-list"]
        for _ in 0..<3 {
            if pushed.isHittable { break }
            filmList.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(pushed.isHittable, "Searched film row cannot receive a real tap")
        pushed.tap()
        // Tapping a row only reveals its guide; the photo edit changes on apply.
        expectLabel(app.staticTexts["film-library-detail-title"], "Kodak Portra 800 (Push 2)")
        XCTAssertTrue(app.staticTexts["film-library-detail-copy"].exists,
                      "The library did not show the focused film's guide")
        let apply = app.buttons["film-library-apply"]
        XCTAssertTrue(apply.exists, "Reading a film guide dismissed the library")
        capture(app, "film-library-guide-detail")
        wait(apply)
        XCTAssertTrue(apply.isHittable, "The apply button cannot commit the focused film")
        apply.tap()
        XCTAssertTrue(app.buttons["film-library-close"].waitForNonExistence(timeout: 15),
                      "Applying a film did not dismiss the library")
        expectLabel(selected, "Kodak Portra 800 (Push 2)")
        let undo = app.buttons["撤销调整"]
        wait(undo)
        XCTAssertTrue(undo.isEnabled, "Film selection was not recorded in normal edit history")
        undo.tap()
        expectLabel(selected, "Kodak Portra 400")
        capture(app, "film-picker-selection-undo")
    }

    @MainActor
    func testFilmCategoriesInlineAndLibrary() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = filmEditor()
        let monochrome = app.buttons["film-category-blackAndWhite"]
        wait(monochrome)
        monochrome.tap()
        let hp5 = app.buttons["film-inline-ilford_hp5_plus_400"]
        wait(hp5)
        XCTAssertTrue(hp5.isHittable, "B&W category did not reveal its inline films")
        hp5.tap()
        expectLabel(app.staticTexts["film-selected-stock"], "Ilford HP5 Plus 400")
        capture(app, "film-picker-inline-black-and-white")

        app.buttons["film-library-open"].tap()
        let count = app.staticTexts["film-library-result-count"]
        expectLabel(count, "25 款胶卷")
        let cinema = app.buttons["film-library-category-cinema"]
        wait(cinema)
        let categories = app.scrollViews["film-library-categories"]
        for _ in 0..<3 {
            if cinema.isHittable { break }
            categories.swipeLeft(velocity: .slow)
        }
        XCTAssertTrue(cinema.isHittable, "Cinema category is not reachable by horizontal scrolling")
        cinema.tap()
        expectLabel(count, "5 款胶卷")
        XCTAssertFalse(app.buttons["film-library-cinestill_800t"].exists,
                       "Cinema filter retained a still-photo stock")
        capture(app, "film-library-cinema-category")
        let vision = app.buttons["film-library-kodak_vision3_500t"]
        wait(vision)
        let cinemaList = app.scrollViews["film-library-list"]
        for _ in 0..<3 {
            if vision.isHittable { break }
            cinemaList.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(vision.isHittable, "Cinema film row cannot receive a real tap")
        vision.tap()
        expectLabel(app.staticTexts["film-library-detail-title"], "Kodak Vision3 500T")
        XCTAssertTrue(app.staticTexts["film-library-detail-copy"].exists,
                      "The cinema film did not show its guide")
        capture(app, "film-library-guide-cinema")
        app.buttons["film-library-apply"].tap()
        XCTAssertTrue(app.buttons["film-library-close"].waitForNonExistence(timeout: 15),
                      "Applying a cinema film did not dismiss the library")
        expectLabel(app.staticTexts["film-selected-stock"], "Kodak Vision3 500T")
        capture(app, "film-picker-selected-cinema")
    }

    /// A keyboard-free library pass that also runs on iPad form sheets:
    /// category filter, guide focus and apply, without touching the edit until
    /// the apply button is pressed.
    @MainActor
    func testFilmLibraryBlackAndWhiteGuideAndApply() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = filmEditor()
        let selected = app.staticTexts["film-selected-stock"]
        expectLabel(selected, "Kodak Portra 400")
        let open = app.buttons["film-library-open"]
        wait(open)
        open.tap()
        let count = app.staticTexts["film-library-result-count"]
        expectLabel(count, "25 款胶卷")
        let monochrome = app.buttons["film-library-category-blackAndWhite"]
        wait(monochrome)
        XCTAssertTrue(monochrome.isHittable, "Black-and-white category is not reachable")
        monochrome.tap()
        expectLabel(count, "4 款胶卷")
        XCTAssertFalse(app.buttons["film-library-cinestill_800t"].exists,
                       "Black-and-white filter retained a colour-negative row")
        let triX = app.buttons["film-library-kodak_tri_x_400"]
        wait(triX)
        XCTAssertTrue(triX.isHittable, "Black-and-white row is not reachable")
        triX.tap()
        expectLabel(app.staticTexts["film-library-detail-title"], "Kodak Tri-X 400")
        XCTAssertTrue(app.staticTexts["film-library-detail-copy"].exists,
                      "Black-and-white film did not show its guide")
        let apply = app.buttons["film-library-apply"]
        wait(apply)
        XCTAssertTrue(apply.isHittable, "The black-and-white apply button is not usable")
        capture(app, "film-library-guide-black-and-white")
        apply.tap()
        XCTAssertTrue(app.buttons["film-library-close"].waitForNonExistence(timeout: 15),
                      "Applying Tri-X did not dismiss the library")
        expectLabel(selected, "Kodak Tri-X 400")
    }

    @MainActor
    func testJPEGQualityConfirmedReopenAndRelaunch() throws {
        continueAfterFailure = false
        var app = editor()
        wait(app.buttons["导出当前照片"])
        var quality = openExport(app)
        let before = try XCTUnwrap(numbers(quality.value).first)
        drag(quality, from: before/100, to: 0.64, range: 0.1...1)
        let chosen = try XCTUnwrap(numbers(quality.value).first)
        XCTAssertGreaterThan(chosen, 10)
        XCTAssertLessThan(chosen, 90)
        app.buttons["HEIF"].tap()
        quality = app.sliders["图像质量"]
        let heif = try XCTUnwrap(numbers(quality.value).first)
        drag(quality, from: heif/100, to: 0.27, range: 0.1...1)
        app.buttons["JPEG"].tap()
        quality = app.sliders["图像质量"]
        XCTAssertEqual(try XCTUnwrap(numbers(quality.value).first), chosen, accuracy: 0.01,
                       "HEIF adjustment contaminated JPEG draft")
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "导出 1 张照片")).firstMatch
        wait(confirm)
        confirm.tap()
        quality = openExport(app)
        XCTAssertEqual(try XCTUnwrap(numbers(quality.value).first), chosen, accuracy: 0.01,
                       "JPEG quality did not restore after confirmed export")
        capture(app, "jpeg-quality-confirmed-reopen")
        app.buttons["取消"].tap()
        app.terminate()
        app = editor()
        quality = openExport(app)
        XCTAssertEqual(try XCTUnwrap(numbers(quality.value).first), chosen, accuracy: 0.01,
                       "JPEG quality did not restore after app relaunch")
        capture(app, "jpeg-quality-after-relaunch")
    }

    @MainActor
    func testFilmEdgeToggleMigratesPostCropAndUndo() throws {
        struct Snapshot: Decodable {
            let edgeEnabled: Bool
            let cropAspect: String
            let post: [Double]
            let source: [Double]
            let postPose: [Double]
            let sourcePose: [Double]
            let canUndo: Bool
        }
        continueAfterFailure = false
        let app = editor(postCropRegression: true)
        let observed = app.otherElements["editor-experiment-geometry-state"]
        wait(observed)
        func snapshot() throws -> Snapshot {
            let value = try XCTUnwrap(observed.value as? String,"Missing actual session geometry snapshot")
            return try JSONDecoder().decode(Snapshot.self,from:Data(value.utf8))
        }
        func assertRect(_ actual: [Double], _ expected: [Double], _ message: String,
                        file: StaticString = #filePath,line: UInt = #line) {
            XCTAssertEqual(actual.count,4,message,file:file,line:line)
            guard actual.count == 4 else { return }
            for index in 0..<4 { XCTAssertEqual(actual[index],expected[index],accuracy:0.000001,message,file:file,line:line) }
        }
        let before = try snapshot()
        XCTAssertFalse(before.edgeEnabled)
        assertRect(before.post,[0.09278350515463923,0.109106529209622,0.79495990836197,0.79495990836197],
                   "Experiment did not start from the actual pre-edge crop")
        assertRect(before.source,[0,0,1,1],"Source framing must initially be untouched")
        capture(app,"edge-migration-before-real-toggle")

        app.buttons["显影前"].tap()
        app.buttons["片边"].tap()
        let edge = app.switches["片边"]
        wait(edge)
        XCTAssertEqual(edge.value as? String,"0")
        edge.tap()
        let enabled = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            (try? snapshot().edgeEnabled) == true
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[enabled],timeout:10),.completed,"Real edge toggle did not update the session")
        let migrated = try snapshot()
        XCTAssertTrue(migrated.edgeEnabled)
        XCTAssertEqual(migrated.cropAspect,"original")
        assertRect(migrated.post,[0,0,1,1],"Finished film canvas is still cropped")
        assertRect(migrated.source,before.post,"Visible post crop did not move into source framing")
        XCTAssertEqual(migrated.sourcePose,before.postPose,"Source framing lost the visible pose")
        XCTAssertTrue(migrated.canUndo,"Migration must be one undoable session edit")

        let undo = app.buttons["撤销调整"]
        wait(undo)
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        let restored = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            (try? snapshot().edgeEnabled) == false
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[restored],timeout:10),.completed,"One undo did not restore pre-edge state")
        let afterUndo = try snapshot()
        XCTAssertFalse(afterUndo.edgeEnabled)
        XCTAssertEqual(afterUndo.cropAspect,before.cropAspect)
        assertRect(afterUndo.post,before.post,"Undo lost the original post selection")
        assertRect(afterUndo.source,before.source,"Undo retained migrated source framing")
        XCTAssertEqual(afterUndo.postPose,before.postPose)
        XCTAssertEqual(afterUndo.sourcePose,before.sourcePose)
        capture(app,"edge-migration-undo-restored")
    }

    @MainActor
    func testFilmGateCropCancelAndCommitKeepsOutputGeometry() throws {
        struct Snapshot: Decodable {
            let edgeEnabled: Bool
            let post: [Double]
            let source: [Double]
            let postPose: [Double]
            let sourcePose: [Double]
        }
        continueAfterFailure = false
        let app = editor(postCropRegression: true)
        let observed = app.otherElements["editor-experiment-geometry-state"]
        wait(observed)
        func snapshot() throws -> Snapshot {
            let value = try XCTUnwrap(observed.value as? String)
            return try JSONDecoder().decode(Snapshot.self, from: Data(value.utf8))
        }
        app.buttons["显影前"].tap()
        app.buttons["片边"].tap()
        let edge = app.switches["片边"]
        wait(edge)
        edge.tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? snapshot().edgeEnabled) == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        let initial = try snapshot()
        let open = app.buttons["film-edge-open-framing"]
        let canvas = app.otherElements["crop-canvas"]

        func mirrorDraft() throws {
            wait(open)
            open.tap()
            wait(canvas)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "crop-ratio-")).count, 0,
                           "Gate framing uses the selected film aperture")
            XCTAssertFalse(try cropDraft(app).flipH)
            app.buttons["crop-flip-h"].tap()
            XCTAssertTrue(try cropDraft(app).flipH)
        }

        try mirrorDraft()
        app.buttons["crop-cancel"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        let cancelled = try snapshot()
        XCTAssertEqual(cancelled.source, initial.source)
        XCTAssertEqual(cancelled.sourcePose, initial.sourcePose)

        try mirrorDraft()
        app.buttons["crop-done"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        let committed = try snapshot()
        XCTAssertEqual(committed.sourcePose, [0, 0, 1, 0])
        XCTAssertEqual(committed.post, initial.post)
        XCTAssertEqual(committed.postPose, initial.postPose)
        let undo = app.buttons["撤销调整"]
        wait(undo)
        undo.tap()
        let undone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (try? snapshot().sourcePose) == initial.sourcePose
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [undone], timeout: 10), .completed)
        let restored = try snapshot()
        XCTAssertEqual(restored.source, initial.source)
        XCTAssertEqual(restored.sourcePose, initial.sourcePose)
        XCTAssertEqual(restored.post, initial.post)
    }

    /// The film-edge panel is one visible column: framing first, then every
    /// option as a chip, with advanced seeds last. This gate fails when the
    /// framing editor shrinks back into a text link or options hide in menus.
    @MainActor
    func testFilmEdgePanelShowsFramingCardAndVisibleGroups() throws {
        continueAfterFailure = false
        let app = editor(filmEdge: true, previewToolsRegression: true)
        let panel = app.scrollViews.firstMatch
        let framing = app.buttons["film-edge-open-framing"]
        let window = app.windows.firstMatch
        wait(window)
        wait(panel)
        wait(framing)
        XCTAssertGreaterThanOrEqual(panel.frame.width, 300, "Edge panel is too narrow for its rows")

        // The only control that changes the visible crop used to be an 11-point
        // text link. It must read as a full-width card right below the switch.
        XCTAssertGreaterThanOrEqual(framing.frame.width, window.frame.width * 0.75,
                                    "Framing editor must span the tool pane")
        XCTAssertGreaterThanOrEqual(framing.frame.height, 56,
                                    "Framing editor must be a card-sized target")
        XCTAssertTrue(framing.label.contains("裁切与旋转"))
        XCTAssertTrue(framing.isHittable, "Framing editor must be reachable without scrolling")
        let edge = app.switches["片边"]
        wait(edge)
        XCTAssertEqual(edge.value as? String, "1")
        XCTAssertLessThan(framing.frame.minY - edge.frame.maxY, 40,
                          "Framing card must sit directly below the master switch")

        // Every choice is a visible chip with the current value selected.
        let format = app.buttons["135 · 全画幅"]
        let scan = app.buttons["片条"]
        wait(format)
        wait(scan)
        XCTAssertTrue(format.isSelected, "Current format chip must expose its selection")
        XCTAssertTrue(scan.isSelected, "Current scan range must expose its selection")
        capture(app, "film-edge-panel-framing-card")

        // Turning the feature off removes the card and explains what it adds.
        edge.tap()
        XCTAssertTrue(framing.waitForNonExistence(timeout: 10),
                      "Framing card must disappear with the feature off")
        XCTAssertTrue(app.staticTexts["开启后会把片边、齿孔、片号与边缘光线叠加到成片上。"].exists,
                      "Disabled panel must explain what the feature adds")
        capture(app, "film-edge-panel-disabled")
        edge.tap()
        wait(framing)
        XCTAssertEqual(edge.value as? String, "1")

        // The card opens the real gate editor and reports a custom framing.
        framing.tap()
        let cropCanvas = app.otherElements["crop-canvas"]
        wait(cropCanvas)
        app.buttons["crop-flip-h"].tap()
        app.buttons["crop-done"].tap()
        XCTAssertTrue(cropCanvas.waitForNonExistence(timeout: 10))
        XCTAssertTrue(framing.label.contains("已调整"),
                      "Framing card must report the adjusted gate crop")
        capture(app, "film-edge-panel-framing-card-adjusted")

        // The gate groups follow in one scrolled column instead of disclosure menus.
        let orientation = app.buttons["横向"]
        scroll(panel, to: orientation)
        XCTAssertTrue(orientation.isHittable, "Gate orientation chips must be visible")
        orientation.tap()
        XCTAssertTrue(orientation.isSelected, "Gate orientation chip did not select")

        let shape = app.buttons["方角"]
        scroll(panel, to: shape)
        XCTAssertTrue(app.staticTexts["片门形状"].isHittable, "Gate shape row is hidden")
        XCTAssertTrue(shape.isHittable, "Gate shape chips are hidden")

        let holes = app.buttons["透亮"]
        scroll(panel, to: holes)
        XCTAssertTrue(app.staticTexts["齿孔"].isHittable, "Hole row is hidden")
        XCTAssertTrue(holes.isSelected, "Current hole style must be selected")

        let frameNumber = app.steppers.matching(NSPredicate(format: "label CONTAINS %@", "片号")).firstMatch
        scroll(panel, to: frameNumber)
        XCTAssertTrue(frameNumber.isHittable, "Frame number row is hidden")
        capture(app, "film-edge-panel-gate-groups")

        // The light sliders and the random seeds remain reachable in the same column.
        for slider in ["边缘灰雾", "片轴漏光"] {
            let element = app.sliders[slider]
            scroll(panel, to: element)
            XCTAssertTrue(element.isHittable, "\(slider) slider is hidden")
        }
        for shuffle in ["更换机身", "重新过片"] {
            let element = app.buttons[shuffle]
            scroll(panel, to: element)
            XCTAssertTrue(element.isHittable, "\(shuffle) button is hidden")
        }
        capture(app, "film-edge-panel-light-and-seeds")
    }

    /// XCUITest's built-in swipe pages most of the panel at once, which can
    /// scroll a target past the viewport. Drag in short steps instead so each
    /// row is checked while it is on screen.
    @MainActor
    private func scroll(_ panel: XCUIElement, to element: XCUIElement, maximum: Int = 10) {
        var attempts = 0
        while !element.isHittable && attempts < maximum {
            let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
            let end = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: end)
            attempts += 1
        }
    }

    @MainActor
    private func expectPhotoPickerFormat(_ expected: String, for cell: XCUIElement) {
        let formatReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            cell.exists && (cell.value as? String) == expected
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [formatReady], timeout: 30), .completed,
                       "Picker did not resolve \(cell.identifier) to \(expected)")
    }

    @MainActor
    private func expectPhotoPickerThumbnails(_ identifiers: [String], in app: XCUIApplication) {
        let thumbnailState = app.otherElements["photo-picker-thumbnail-state"]
        let thumbnailsReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let ready = Set((thumbnailState.value as? String ?? "").split(separator: "|").map(String.init))
            return identifiers.allSatisfy { ready.contains($0) }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [thumbnailsReady], timeout: 40), .completed,
                       "Visible picker cells must show real thumbnails before selection")
    }

    /// The system PhotoKit picker runs in its own process. iOS 26 exposes its
    /// grid as `PXGGridLayout-Info` images; older releases surface collection
    /// cells. Tap whichever representation the running OS publishes.
    @MainActor
    private func selectFirstSystemPickerPhoto(in app: XCUIApplication) {
        let gridPhoto = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        let gridCell = app.collectionViews.cells.firstMatch
        let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            gridPhoto.exists || gridCell.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [appeared], timeout: 30), .completed,
                       "The system picker showed no selectable photo")
        if gridPhoto.exists { gridPhoto.tap() } else { gridCell.tap() }
    }

    @MainActor
    func testPhotoPickerRAWBadgesOriginalsAndOrder() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchEnvironment["FILMSIM_PICKER_DIAGNOSTICS"] = "1"
        app.launchEnvironment["FILMSIM_PHOTO_PICKER_DIAGNOSTICS"] = "1"
        let fixture = ProcessInfo.processInfo.environment["FILMSIM_PHOTO_IMPORT_FIXTURE_NAME"] ?? "FilmSimPhotoImportExperiment-raw-picker"
        app.launchArguments = ["--filmsim-photo-import-experiment", fixture]
        app.launch()
        wait(app.staticTexts["photo-import-experiment-ready"],timeout:120)
        let value = try XCTUnwrap(app.otherElements["photo-import-experiment-manifest"].value as? String)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(value.utf8)) as? [String:Any])
        XCTAssertEqual(manifest["verificationPassed"] as? Bool,true)
        let assets = try XCTUnwrap(manifest["assets"] as? [[String:Any]])
        func asset(_ kind: String) throws -> [String:Any] { try XCTUnwrap(assets.first { $0["kind"] as? String == kind }) }
        func id(_ kind: String) throws -> String { try XCTUnwrap(try asset(kind)["id"] as? String) }
        app.buttons["photo-import-experiment-open-picker"].tap()
        let jpegID = try id("jpeg"), pairID = try id("jpegPrimaryPair"), singleID = try id("singleDNG")
        let assetIDs = try assets.map { try XCTUnwrap($0["id"] as? String) }
        expectPhotoPickerThumbnails(assetIDs, in: app)
        for (item, identifier) in zip(assets, assetIDs) {
            let cell = app.buttons["photo-picker-asset-"+identifier]
            let isRAW = try XCTUnwrap(item["expectedRAW"] as? Bool)
            expectPhotoPickerFormat(isRAW ? "RAW" : "图片", for: cell)
        }
        capture(app,"photo-picker-raw-badges-before-selection")
        let jpeg = app.buttons["photo-picker-asset-"+jpegID]
        let pair = app.buttons["photo-picker-asset-"+pairID]
        let single = app.buttons["photo-picker-asset-"+singleID]
        jpeg.tap(); pair.tap(); single.tap()
        XCTAssertTrue(jpeg.label.contains("第 1 张"))
        XCTAssertTrue(pair.label.contains("第 2 张"))
        XCTAssertTrue(single.label.contains("第 3 张"))
        app.buttons["RAW"].tap()
        XCTAssertFalse(jpeg.exists,"RAW filter retained a JPEG-only asset")
        XCTAssertTrue(pair.exists && single.exists)
        XCTAssertTrue(pair.label.contains("第 2 张"),"Filtering changed selection order")
        capture(app,"photo-picker-raw-filter-keeps-selection-order")
        app.buttons["photo-picker-import"].tap()
        let report = app.otherElements["photo-import-experiment-selection"]
        let finished = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard let text = report.value as? String,
                  let json = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [String:Any] else { return false }
            return json["status"] as? String == "passed"
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[finished],timeout:120),.completed,"Selected original resource validation failed: \(String(describing:report.value))")
        let selection = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(try XCTUnwrap(report.value as? String).utf8)) as? [String:Any])
        XCTAssertEqual(selection["identifiers"] as? [String],[jpegID,pairID,singleID])
        let imported = try XCTUnwrap(selection["items"] as? [[String:Any]])
        XCTAssertEqual(imported.compactMap { $0["kind"] as? String },["jpeg","jpegPrimaryPair","singleDNG"])
        XCTAssertEqual(imported.compactMap { $0["isRAW"] as? Bool },[false,true,true])
        for (item,kind) in zip(imported,["jpeg","jpegPrimaryPair","singleDNG"]) {
            XCTAssertEqual(item["sha256"] as? String,try asset(kind)["expectedSHA256"] as? String)
        }
        capture(app,"photo-picker-original-import-order-verified")
    }

    @MainActor
    func testImportSheetRecommendationAndLibraryRAW() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchEnvironment["FILMSIM_PHOTO_PICKER_DIAGNOSTICS"] = "1"
        let fixture = ProcessInfo.processInfo.environment["FILMSIM_PHOTO_IMPORT_FIXTURE_NAME"] ?? "FilmSimPhotoImportExperiment-raw-picker"
        app.launchArguments = ["--filmsim-photo-import-experiment",fixture]
        app.launch()
        wait(app.staticTexts["photo-import-experiment-ready"],timeout:120)
        let manifestText = try XCTUnwrap(app.otherElements["photo-import-experiment-manifest"].value as? String)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(manifestText.utf8)) as? [String:Any])
        let assets = try XCTUnwrap(manifest["assets"] as? [[String:Any]])
        let paired = try XCTUnwrap(assets.first { $0["kind"] as? String == "jpegPrimaryPair" })
        let identifier = try XCTUnwrap(paired["id"] as? String)
        let filename = try XCTUnwrap(paired["importedFilename"] as? String)
        app.terminate(); app.launchArguments = []; app.launch()
        let plus = app.buttons["library-add-photo"]
        let recommendation = app.staticTexts["raw-import-recommendation"]
        let photoLibrary = app.buttons["照片图库"]
        let cell = app.buttons["photo-picker-asset-"+identifier]
        let importButton = app.buttons["photo-picker-import"]
        wait(plus)
        plus.tap()
        wait(recommendation)
        XCTAssertTrue(recommendation.label.contains("建议导入 RAW"))
        capture(app,"raw-import-recommendation-in-import-sheet")
        photoLibrary.tap()
        expectPhotoPickerThumbnails([identifier], in: app)
        expectPhotoPickerFormat("RAW", for: cell)
        cell.tap()
        XCTAssertTrue(cell.label.contains("第 1 张"))

        app.buttons["取消"].tap()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !importButton.exists && plus.exists && plus.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 15), .completed)
        plus.tap()
        wait(photoLibrary)
        photoLibrary.tap()
        expectPhotoPickerThumbnails([identifier], in: app)
        expectPhotoPickerFormat("RAW", for: cell)
        wait(importButton)
        XCTAssertFalse(importButton.isEnabled, "The reopened picker kept the cancelled selection")
        XCTAssertFalse(cell.label.contains("已选择"))
        cell.tap()
        importButton.tap()
        let pickerDismissed = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            !importButton.exists && !app.staticTexts["正在导入照片"].exists
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[pickerDismissed],timeout:120),.completed)
        let imported = app.buttons.matching(NSPredicate(format:"label == %@",filename+"，RAW")).firstMatch
        for _ in 0..<18 {
            if imported.exists { break }
            app.swipeUp()
        }
        wait(imported)
        XCTAssertTrue(imported.label.hasSuffix("，RAW"),"The actual root import persisted the JPEG companion")
        capture(app,"root-library-import-keeps-original-raw")
    }

    // Run on an isolated Simulator with Photos access denied for FilmSim and
    // one local JPEG seeded in the system Photos library.
    @MainActor
    func testDeniedPhotoLibraryCanUseSystemPhotoPicker() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launch()

        let addPhoto = app.buttons["library-add-photo"]
        let photoLibrary = app.buttons["照片图库"]
        let fallback = app.buttons["photo-picker-system-fallback"]
        let customImport = app.buttons["photo-picker-import"]
        let systemCancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消", "Close", "关闭"])).firstMatch
        let libraryPhotos = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "library-photo-"))
        wait(addPhoto)
        let initialIDs = Set(libraryPhotos.allElementsBoundByIndex.map(\.identifier))

        func openSystemPicker() {
            addPhoto.tap()
            wait(photoLibrary)
            photoLibrary.tap()
            wait(app.buttons["打开设置"])
            wait(fallback)
            fallback.tap()
            let presented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !customImport.exists && systemCancel.exists && systemCancel.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [presented], timeout: 20), .completed,
                           "The system picker must replace the denied FilmSim picker")
        }

        openSystemPicker()
        capture(app, "system-photo-picker-opened-without-library-access")
        systemCancel.tap()
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !systemCancel.exists && addPhoto.exists && addPhoto.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 15), .completed)
        XCTAssertEqual(Set(libraryPhotos.allElementsBoundByIndex.map(\.identifier)), initialIDs)

        openSystemPicker()
        selectFirstSystemPickerPhoto(in: app)
        let systemAdd = app.buttons.matching(NSPredicate(format: "label IN %@ OR label BEGINSWITH %@",
                                                            ["Add", "Done", "添加", "完成"], "Add ")).firstMatch
        wait(systemAdd)
        let addEnabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            systemAdd.exists && systemAdd.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [addEnabled], timeout: 20), .completed,
                       "Selecting a system photo did not enable the add button")
        systemAdd.tap()
        let imported = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !systemCancel.exists && !app.staticTexts["正在导入照片"].exists &&
            libraryPhotos.allElementsBoundByIndex.contains { !initialIDs.contains($0.identifier) }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [imported], timeout: 60), .completed,
                       "A photo explicitly picked in the system picker must reach the FilmSim gallery")
        capture(app, "system-photo-picker-imported-without-library-access")
    }

    private struct LifecycleSnapshot: Codable {
        let phase: String
        let inactiveCount: Int
        let backgroundCount: Int
        let generation: Int
        let renderRequests: Int
        let renderStarts: Int
        let releases: Int
        let textureID: String?
        let rendering: Bool
    }
    private enum LifecycleObservationError: Error { case unavailable }

    private func logLifecycle(_ label: String,_ value: LifecycleSnapshot) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        print("FILMSIM_LIFECYCLE \(label) \(String(decoding:try encoder.encode(value),as:UTF8.self))")
    }

    @MainActor
    private func lifecycleSnapshot(_ app: XCUIApplication) throws -> LifecycleSnapshot {
        let observed = app.otherElements["editor-experiment-lifecycle-state"]
        guard observed.exists,let value = observed.value as? String else { throw LifecycleObservationError.unavailable }
        return try JSONDecoder().decode(LifecycleSnapshot.self,from:Data(value.utf8))
    }

    @MainActor
    private func waitForLifecyclePreview(_ app: XCUIApplication) throws -> LifecycleSnapshot {
        let ready = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard let value = try? self.lifecycleSnapshot(app) else { return false }
            return value.phase == "active" && !(value.textureID ?? "").isEmpty && !value.rendering
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:45),.completed,"Real editor preview did not settle")
        return try lifecycleSnapshot(app)
    }

    @MainActor
    func testSystemPanelsKeepEditorPreview() throws {
        continueAfterFailure = false
        let app = editor(sceneLifecycleRegression: true)
        let first = try waitForLifecyclePreview(app)
        try logLifecycle("system-panels-initial",first)
        capture(app,"system-panels-editor-before")
        let springboard = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        for (name,x) in [("control-center",0.98),("notification-center",0.5)] {
            let before = try lifecycleSnapshot(app)
            try logLifecycle(name+"-before",before)
            let top = app.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.005))
            top.press(forDuration:0.05,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:x,dy:0.72)))
            Thread.sleep(forTimeInterval:1)
            print("FILMSIM_LIFECYCLE \(name)-open applicationState=\(app.state.rawValue)")
            let attachment = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
            attachment.name = name+"-actually-open"; attachment.lifetime = .keepAlways; add(attachment)
            // The system panel covers the app's accessibility surface. Dismiss
            // with a screen gesture, then inspect cumulative real transitions.
            // Control Center dismisses from its content. Notification Center
            // requires the system home-indicator gesture on this Simulator.
            let startY = name == "notification-center" ? 0.99 : 0.84
            springboard.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:startY))
                .press(forDuration:0.05,thenDragTo:springboard.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.20)))
            let returned = try waitForLifecyclePreview(app)
            try logLifecycle(name+"-returned",returned)
            XCTAssertGreaterThan(returned.inactiveCount,before.inactiveCount,"System panel did not exercise inactive")
            XCTAssertEqual(returned.textureID,first.textureID,"System panel replaced or cleared the displayed texture")
            XCTAssertEqual(returned.renderRequests,first.renderRequests,"Returning from a system panel requested another render")
            XCTAssertEqual(returned.renderStarts,first.renderStarts,"Returning from a system panel redeveloped the photo")
            if name == "control-center" {
                XCTAssertEqual(returned.backgroundCount,before.backgroundCount,"Control Center unexpectedly backgrounded the app")
                XCTAssertEqual(returned.generation,before.generation,"Inactive/active invalidated the editor generation")
                XCTAssertEqual(returned.releases,before.releases,"Inactive released the preview cache")
            } else {
                // iOS 27 may emit a background cycle while dismissing the
                // notification cover sheet. It must still keep the same small
                // display texture and perform no new development.
                let backgroundCycles = returned.backgroundCount-before.backgroundCount
                XCTAssertTrue((0...1).contains(backgroundCycles),"Notification dismissal made unexpected background cycles")
                XCTAssertEqual(returned.releases-before.releases,backgroundCycles,"Notification dismissal reclaimed cache more than once")
                if backgroundCycles == 0 {
                    XCTAssertEqual(returned.generation,before.generation,"Inactive notification panel invalidated the editor generation")
                }
            }
            capture(app,name+"-same-preview-after-dismiss")
        }
    }

    @MainActor
    func testBackgroundReclaimsCacheWithoutRedeveloping() throws {
        continueAfterFailure = false
        let app = editor(sceneLifecycleRegression:true)
        let before = try waitForLifecyclePreview(app)
        try logLifecycle("background-before",before)
        capture(app,"background-editor-before")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for:.runningBackground,timeout:10),"Home did not background the app")
        Thread.sleep(forTimeInterval:0.6)
        app.activate()
        let restored = try waitForLifecyclePreview(app)
        try logLifecycle("background-restored",restored)
        XCTAssertGreaterThan(restored.backgroundCount,before.backgroundCount,"Background transition was not observed")
        XCTAssertEqual(restored.releases,before.releases+1,"One background transition must release once")
        XCTAssertEqual(restored.textureID,before.textureID,"Background discarded the small displayed texture")
        XCTAssertEqual(restored.renderRequests,before.renderRequests,"Foreground requested a redundant preview restore")
        XCTAssertEqual(restored.renderStarts,before.renderStarts,"Foreground redeveloped an already displayed photo")
        XCTAssertGreaterThan(restored.generation,before.generation,"Background did not invalidate stale preview work")
        Thread.sleep(forTimeInterval:0.6)
        let settled = try lifecycleSnapshot(app)
        try logLifecycle("background-settled",settled)
        XCTAssertEqual(settled.renderRequests,restored.renderRequests,"Foreground scheduled a duplicate delayed render")
        XCTAssertEqual(settled.renderStarts,restored.renderStarts,"Foreground redeveloped twice")
        capture(app,"background-cache-released-display-preserved")
    }

    @MainActor
    func testMemoryWarningKeepsDisplayedEditorPreview() throws {
        continueAfterFailure = false
        let app = editor(sceneLifecycleRegression:true)
        let before = try waitForLifecyclePreview(app)
        try logLifecycle("memory-warning-before",before)
        capture(app,"memory-warning-editor-before")
        app.buttons["editor-experiment-memory-warning"].tap()
        let released = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            (try? self.lifecycleSnapshot(app).releases) == before.releases+1
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[released],timeout:10),.completed,"Memory warning did not reach the production modifier")
        let after = try lifecycleSnapshot(app)
        try logLifecycle("memory-warning-after",after)
        XCTAssertEqual(after.textureID,before.textureID,"Memory warning blanked the displayed preview")
        XCTAssertEqual(after.generation,before.generation,"Memory warning invalidated requested preview work")
        XCTAssertFalse(after.rendering)
        XCTAssertEqual(after.renderRequests,before.renderRequests,"Memory warning immediately requested another render")
        XCTAssertEqual(after.renderStarts,before.renderStarts,"Memory warning immediately redeveloped the photo")
        Thread.sleep(forTimeInterval:0.6)
        let settled = try lifecycleSnapshot(app)
        try logLifecycle("memory-warning-settled",settled)
        XCTAssertEqual(settled.textureID,before.textureID,"Asynchronous cache reclamation removed displayed pixels")
        XCTAssertEqual(settled.renderStarts,before.renderStarts,"Delayed memory-warning work restarted development")
        capture(app,"memory-warning-keeps-displayed-preview")
    }

    private struct CompareSnapshotState: Codable {
        let stage: String
        let snapshotReady: Bool
        let previewReady: Bool
        let snapshotPreview: Bool
        let hasOriginal: Bool
        let comparing: Bool
        let showingOriginal: Bool
        let rendering: Bool
        let error: String?
    }

    @MainActor
    private func compareSnapshotState(_ app: XCUIApplication) throws -> CompareSnapshotState {
        let observed = app.descendants(matching: .any).matching(identifier: "editor-compare-state").firstMatch
        guard observed.exists, let value = observed.value as? String else {
            throw LifecycleObservationError.unavailable
        }
        return try JSONDecoder().decode(CompareSnapshotState.self, from: Data(value.utf8))
    }

    @MainActor
    private func waitCompareSnapshotState(_ app: XCUIApplication, _ message: String,
                                          matches: @escaping (CompareSnapshotState) -> Bool) throws -> CompareSnapshotState {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = try? self.compareSnapshotState(app) else { return false }
            return matches(value)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 30), .completed, message)
        let value = try compareSnapshotState(app)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        print("FILMSIM_COMPARE_STATE \(message) \(String(decoding: try encoder.encode(value), as: UTF8.self))")
        return value
    }

    @MainActor
    private func sampledRGB(_ app: XCUIApplication, frame: CGRect, size: Int = 32) throws -> [UInt8] {
        let image = try screenshotCropped(app, frame: frame)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        try pixels.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: size, height: size,
                bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                throw LifecycleObservationError.unavailable
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        return pixels
    }

    private func meanAbsoluteRGBDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        var total = 0
        for index in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<3 {
                total += abs(Int(a[index + channel]) - Int(b[index + channel]))
            }
        }
        return Double(total) / Double((a.count / 4) * 3 * 255)
    }

    private func luminanceSpread(_ pixels: [UInt8]) -> Double {
        let values = stride(from: 0, to: pixels.count, by: 4).map {
            (Int(pixels[$0]) + Int(pixels[$0 + 1]) + Int(pixels[$0 + 2])) / 3
        }
        return Double((values.max() ?? 0) - (values.min() ?? 0)) / 255
    }

    @MainActor
    func testHoldCompareOnReopenedSnapshotShowsOriginalWithoutDevelopment() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor(compareSnapshotRegression: true)
        let state = app.descendants(matching: .any).matching(identifier: "editor-compare-state").firstMatch
        wait(state)
        let prepared = try waitCompareSnapshotState(app, "snapshot published for the current edit") {
            $0.stage == "snapshotReady" && $0.snapshotReady
        }
        XCTAssertNil(prepared.error)
        let reopen = app.buttons["editor-compare-reopen"]
        wait(reopen)
        XCTAssertTrue(reopen.isEnabled, "Snapshot was not available for a fast reopen")
        reopen.tap()
        let seeded = try waitCompareSnapshotState(app, "cached photo reopened without a display original") {
            $0.snapshotPreview && $0.previewReady && !$0.rendering && !$0.hasOriginal && !$0.comparing
        }
        XCTAssertNil(seeded.error)
        let before = try waitForLifecyclePreview(app)
        try logLifecycle("compare-snapshot-reopened", before)
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(canvas)
        let editedViewport = try viewportSnapshot(app)
        let canvasFrame = canvas.frame
        let frame = canvasFrame.insetBy(dx: canvasFrame.width * 0.12, dy: canvasFrame.height * 0.20)
        let edited = try sampledRGB(app, frame: frame)
        let editedSpread = luminanceSpread(edited)
        XCTAssertGreaterThan(editedSpread, 0.03, "The reopened snapshot display is blank")
        capture(app, "compare-snapshot-edited-display")
        let toggle = app.buttons["editor-compare-toggle"]
        wait(toggle)
        XCTAssertTrue(toggle.isEnabled, "The snapshot-backed preview could not start compare")
        // Releasing a short hold keeps the snapshot request alive.
        toggle.tap()
        let loading = try sampledRGB(app, frame: frame)
        XCTAssertGreaterThan(luminanceSpread(loading), 0.03,
                             "Compare blanked the display while preparing the camera original")
        toggle.tap()
        _ = try waitCompareSnapshotState(app, "short hold restored the edited view") {
            !$0.comparing && !$0.showingOriginal
        }
        let restoredAfterShortHold = try sampledRGB(app, frame: frame)
        XCTAssertLessThan(meanAbsoluteRGBDifference(restoredAfterShortHold, edited), 0.01,
                          "Short hold release did not restore the developed frame")
        // Publication must not require the finger to remain down. Let the
        // already-requested source finish and assert it cached for this frame.
        let cached = try waitCompareSnapshotState(app,
            "released compare request finished and cached its source") {
            !$0.comparing && !$0.showingOriginal && $0.hasOriginal
        }
        XCTAssertNil(cached.error)
        let cachedPixels = try sampledRGB(app, frame: frame)
        XCTAssertLessThan(meanAbsoluteRGBDifference(cachedPixels, edited), 0.01,
                          "Caching the released compare source changed the edited view")
        // A sustained hold must now show the cached original immediately.
        toggle.tap()
        let original = try waitCompareSnapshotState(app, "cached camera original shown for sustained compare") {
            $0.comparing && $0.showingOriginal && $0.hasOriginal
        }
        XCTAssertNil(original.error)
        let after = try lifecycleSnapshot(app)
        try logLifecycle("compare-snapshot-original", after)
        XCTAssertEqual(after.textureID, before.textureID, "Compare replaced the developed preview texture")
        XCTAssertEqual(after.renderStarts, before.renderStarts, "Compare ran film development")
        XCTAssertEqual(after.renderRequests, before.renderRequests, "Compare requested a new film preview")
        XCTAssertEqual(after.generation, before.generation, "Compare invalidated the snapshot preview generation")
        let originalLabel = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "原片"),
                                                      object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [originalLabel], timeout: 5), .completed,
                       "Canvas accessibility still reports the developed frame")
        let originalViewport = try viewportSnapshot(app)
        if abs(editedViewport.imageWidth - editedViewport.imageHeight) > 3 {
            XCTAssertNotEqual(originalViewport.imageWidth > originalViewport.imageHeight,
                              editedViewport.imageWidth > editedViewport.imageHeight,
                              "Compare inherited the developed frame's quarter turn")
        }
        let source = try sampledRGB(app, frame: frame)
        let sourceSpread = luminanceSpread(source)
        XCTAssertGreaterThan(sourceSpread, 0.03, "The held camera original is blank")
        let difference = meanAbsoluteRGBDifference(source, edited)
        print("FILMSIM_COMPARE_SNAPSHOT originalRenderedDifference=\(difference) editedSpread=\(editedSpread) sourceSpread=\(sourceSpread)")
        XCTAssertGreaterThan(difference, 0.02,
                             "Held compare showed the developed frame instead of the camera source")
        capture(app, "compare-snapshot-held-original")
        toggle.tap()
        _ = try waitCompareSnapshotState(app, "release restored the developed frame") {
            !$0.comparing && !$0.showingOriginal
        }
        let restored = try sampledRGB(app, frame: frame)
        XCTAssertLessThan(meanAbsoluteRGBDifference(restored, edited), 0.01,
                          "Releasing compare did not restore the developed frame")
        let released = try lifecycleSnapshot(app)
        try logLifecycle("compare-snapshot-released", released)
        XCTAssertEqual(released.renderStarts, before.renderStarts, "Release restarted film development")
        XCTAssertEqual(released.generation, before.generation, "Release invalidated the snapshot preview")
        let restoredLabel = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "编辑结果"),
                                                      object: canvas)
        XCTAssertEqual(XCTWaiter.wait(for: [restoredLabel], timeout: 5), .completed,
                       "Canvas accessibility did not return to the developed frame")
        capture(app, "compare-snapshot-released-developed")
    }

    @MainActor
    func testPreviewSnapshotExportRegression() throws {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-export-experiment", experimentName, "--session-export",
                               "--preview-snapshot-regression"]
        configureMetalValidation(app)
        app.launch()
        let state = app.otherElements["preview-snapshot-export-regression-state"]
        wait(state, timeout: 60)
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _,_ in
            guard let value = state.value as? String else { return false }
            return value == "passed" || value.hasPrefix("failed:")
        }, object: state)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 240), .completed,
                       "Preview snapshot export regression did not finish")
        XCTAssertEqual(state.value as? String, "passed",
                       "Preview snapshot export regression failed: \(String(describing: state.value))")
        print("FILMSIM_PREVIEW_SNAPSHOT_EXPORT \(state.value ?? "")")
        capture(app, "preview-snapshot-export-completed")
    }

    private struct PreviewViewportSnapshot: Codable {
        let scale: Double
        let offsetX: Double
        let offsetY: Double
        let limitX: Double
        let limitY: Double
        let imageWidth: Double
        let imageHeight: Double
        let viewportWidth: Double
        let viewportHeight: Double
        let coordinatorID: String?
    }

    private struct EditorPresentationSnapshot: Codable {
        let fullScreen: Bool
        let finishedPreviewReady: Bool
        let stage: String
        let tool: String
    }

    @MainActor
    private func editorPresentation(_ app: XCUIApplication) throws -> EditorPresentationSnapshot {
        let element = app.descendants(matching: .any).matching(identifier: "editor-presentation-state").firstMatch
        let value = try XCTUnwrap(element.value as? String, "Missing actual editor presentation diagnostics")
        return try JSONDecoder().decode(EditorPresentationSnapshot.self, from: Data(value.utf8))
    }

    @MainActor
    private func waitEditorPresentation(_ app: XCUIApplication, _ label: String,
                                        matches: @escaping (EditorPresentationSnapshot) -> Bool) throws -> EditorPresentationSnapshot {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let value = try? self.editorPresentation(app) else { return false }
            return matches(value)
        }, object: nil)
        let result = XCTWaiter.wait(for: [expected], timeout: 20)
        XCTAssertEqual(result, .completed, label)
        let value = try editorPresentation(app)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        print("FILMSIM_EDITOR_PRESENTATION \(label) \(String(decoding: try encoder.encode(value), as: UTF8.self))")
        return value
    }

    @MainActor
    private func logEditorChrome(_ app: XCUIApplication, _ label: String) {
        let observed = app.descendants(matching: .any).matching(identifier: "editor-presentation-state").firstMatch
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        print("FILMSIM_EDITOR_CHROME \(label) presentation=\(String(describing: observed.value)) canvas=\(canvas.frame) screen=\(app.frame)")
        for text in ["返回图库", "更多编辑选项", "导出当前照片", "显影前", "显影后", "editor-more-options"] {
            let query = app.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", text, text))
            print("FILMSIM_EDITOR_CHROME_QUERY \(label) text=\(text) count=\(query.count)")
            for button in query.allElementsBoundByIndex {
                print("FILMSIM_EDITOR_CHROME_BUTTON \(label) id=\(button.identifier) label=\(button.label) frame=\(button.frame) exists=\(button.exists) hittable=\(button.isHittable) enabled=\(button.isEnabled)")
            }
        }
    }

    @MainActor
    private func assertFullscreenEditorImage(_ app: XCUIApplication, _ canvas: XCUIElement, _ label: String) throws {
        logEditorChrome(app, label)
        let bounds = app.frame, frame = canvas.frame
        XCTAssertEqual(frame.minX, bounds.minX, accuracy: 2, label+": image surface does not reach the screen left")
        XCTAssertEqual(frame.minY, bounds.minY, accuracy: 2, label+": image surface does not reach the screen top")
        XCTAssertEqual(frame.width, bounds.width, accuracy: 2, label+": image surface is not full screen width")
        XCTAssertEqual(frame.height, bounds.height, accuracy: 2, label+": image surface is not full screen height")
        for button in ["返回图库", "更多编辑选项", "导出当前照片", "显影前", "显影后"] {
            XCTAssertFalse(app.buttons[button].exists, label+": editor chrome remains accessible: "+button)
        }
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "preview-histogram").firstMatch.exists,
                       label+": histogram obscures the full-screen image")
        XCTAssertTrue((canvas.value as? String ?? "").contains("编辑结果"), label+": canvas is displaying the original comparison")
        // Inspect real drawable pixels, independently of the claimed texture or
        // presentation flags. These controlled gradient fixtures cannot be black.
        let image = try screenshotCropped(app, frame: frame)
        var bytes = [UInt8](repeating: 0, count: 48*48*4)
        let decoded = bytes.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: 48, height: 48,
                bitsPerComponent: 8, bytesPerRow: 48*4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 48, height: 48)); return true
        }
        XCTAssertTrue(decoded)
        let luminances = stride(from: 0, to: bytes.count, by: 4).map {
            (Double(bytes[$0])+Double(bytes[$0+1])+Double(bytes[$0+2]))/(255*3)
        }
        let visibleFraction = Double(luminances.filter { $0 > 0.075 }.count)/Double(luminances.count)
        let spread = (luminances.max() ?? 0)-(luminances.min() ?? 0)
        XCTAssertGreaterThan(visibleFraction, 0.15, label+": full-screen Metal image is blank or black")
        XCTAssertGreaterThan(spread, 0.08, label+": full-screen image has no visible photo content")
        print("FILMSIM_EDITOR_FULLSCREEN_PIXELS \(label) frame=\(frame) visible=\(visibleFraction) spread=\(spread)")
    }

    @MainActor
    private func viewportSnapshot(_ app: XCUIApplication) throws -> PreviewViewportSnapshot {
        let canvas = app.descendants(matching:.any).matching(identifier:"preview-canvas").firstMatch
        guard canvas.exists,let value = canvas.value as? String,let first = value.firstIndex(of:"{") else {
            throw LifecycleObservationError.unavailable
        }
        return try JSONDecoder().decode(PreviewViewportSnapshot.self,from:Data(value[first...].utf8))
    }

    @MainActor
    private func waitForViewport(_ app: XCUIApplication,_ message: String,
                                 matches: @escaping (PreviewViewportSnapshot) -> Bool) throws -> PreviewViewportSnapshot {
        let expected = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard let state = try? self.viewportSnapshot(app) else { return false }
            return matches(state)
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[expected],timeout:12),.completed,message)
        let value = try viewportSnapshot(app)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        print("FILMSIM_VIEWPORT \(message) \(String(decoding:try encoder.encode(value),as:UTF8.self))")
        return value
    }

    @MainActor
    private func assertNoDevelopment(_ app: XCUIApplication,since before: LifecycleSnapshot,_ message: String) throws {
        let after = try lifecycleSnapshot(app)
        try logLifecycle(message,after)
        XCTAssertEqual(after.textureID,before.textureID,message+": displayed texture changed")
        XCTAssertEqual(after.renderRequests,before.renderRequests,message+": requested photo rendering")
        XCTAssertEqual(after.renderStarts,before.renderStarts,message+": redeveloped photo")
        XCTAssertEqual(after.generation,before.generation,message+": invalidated preview generation")
    }

    @MainActor
    func testEditorLandscapeFullscreenKeepsZoomAndReturnsToTools() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor(previewToolsRegression: true)
        _ = try waitForLifecyclePreview(app)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "system-toolbar-state").firstMatch.exists,
                       "Ordinary iPhone editor must retain its existing chrome")
        XCTAssertEqual(app.navigationBars.count, 0, "Ordinary iPhone editor must not acquire Duo navigation bars")
        let compactPolicy = try interfaceOrientationPolicy(app)
        XCTAssertFalse(compactPolicy.expandedDisplay)
        XCTAssertEqual(compactPolicy.supportedMask,
                       UIInterfaceOrientationMask([.portrait, .landscapeLeft, .landscapeRight]).rawValue,
                       "An open compact-phone editor must let the system rotate the window")
        XCTAssertEqual(compactPolicy.interfaceOrientation, UIInterfaceOrientation.portrait.rawValue)
        XCTAssertLessThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height)
        let initialCanvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(initialCanvas)
        // Verify a real rotation and the actual Metal surface, independently
        // of the requested direction or claimed presentation flags.
        XCUIDevice.shared.orientation = .landscapeLeft
        let initialScreenCovered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = initialCanvas.frame, screen = app.frame
            return abs(frame.minX-screen.minX) < 2 && abs(frame.minY-screen.minY) < 2 &&
                abs(frame.width-screen.width) < 2 && abs(frame.height-screen.height) < 2
        }, object: nil)
        let initialLandscapeStatus = XCTWaiter.wait(for: [initialScreenCovered], timeout: 8)
        if initialLandscapeStatus != .completed {
            logEditorChrome(app, "initial-landscape-surface-not-fullscreen")
            _ = try interfaceOrientationPolicy(app)
            let pane = app.descendants(matching: .any).matching(identifier: "editor-pane-layout-state").firstMatch
            print("FILMSIM_EDITOR_ROTATION_FAILURE window=\(app.windows.firstMatch.frame) pane=\(String(describing: pane.value))")
            capture(app, "editor-landscape-surface-not-fullscreen")
        }
        XCTAssertEqual(initialLandscapeStatus, .completed,
                       "Physical landscape rotation left the real Metal photo surface smaller than the screen")
        XCUIDevice.shared.orientation = .portrait
        let initialPortraitReturned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["更多编辑选项"].exists && app.buttons["更多编辑选项"].isHittable
        }, object: nil)
        let initialReturnStatus = XCTWaiter.wait(for: [initialPortraitReturned], timeout: 10)
        if initialReturnStatus != .completed {
            logEditorChrome(app, "initial-portrait-header-not-hittable")
            capture(app, "editor-portrait-header-not-hittable-after-first-rotation")
        }
        XCTAssertEqual(initialReturnStatus, .completed,
                       "Initial physical rotation did not return to usable portrait tools")
        app.buttons["显影后"].tap(); app.buttons["色彩"].tap()
        let portrait = try waitEditorPresentation(app, "portrait-color-tools-ready") {
            !$0.fullScreen && $0.finishedPreviewReady
        }
        let before = try waitForLifecyclePreview(app)
        let canvas = app.descendants(matching: .any).matching(identifier: "preview-canvas").firstMatch
        wait(canvas)
        app.buttons["editor-more-options"].tap()
        app.buttons["editor-histogram-toggle"].tap()
        let histogram = app.descendants(matching: .any).matching(identifier: "preview-histogram").firstMatch
        wait(histogram)
        let portraitFrame = canvas.frame
        canvas.doubleTap()
        let zoomed = try waitForViewport(app, "portrait-zoom-before-landscape") { abs($0.scale-2.5) < 0.01 }
        var expectedScale = zoomed.scale
        capture(app, "editor-portrait-tools-before-fullscreen")

        for physical: UIDeviceOrientation in [.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = physical
            let screenCovered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let frame = canvas.frame, screen = app.frame
                return abs(frame.minX-screen.minX) < 2 && abs(frame.minY-screen.minY) < 2 &&
                    abs(frame.width-screen.width) < 2 && abs(frame.height-screen.height) < 2
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [screenCovered], timeout: 12), .completed,
                           "Physical landscape rotation did not make the real Metal photo surface cover the entire screen")
            let coordinator = try XCTUnwrap(zoomed.coordinatorID, "Canvas diagnostics must identify its actual coordinator")
            XCTAssertFalse(coordinator.isEmpty)
            let state = try waitEditorPresentation(app, "fullscreen-physical-\(physical.rawValue)") {
                $0.fullScreen && $0.finishedPreviewReady
            }
            XCTAssertEqual(state.stage, portrait.stage); XCTAssertEqual(state.tool, portrait.tool)
            let rotated = try waitForViewport(app, "fullscreen-viewport-\(physical.rawValue)") {
                $0.viewportWidth > $0.viewportHeight && abs($0.scale-expectedScale) < 0.01
            }
            XCTAssertGreaterThan(app.windows.firstMatch.frame.width, app.windows.firstMatch.frame.height,
                                 "The editor's landscape window must be a real landscape window")
            let policy = try interfaceOrientationPolicy(app)
            XCTAssertFalse(policy.expandedDisplay)
            XCTAssertEqual(policy.supportedMask,
                           UIInterfaceOrientationMask([.portrait, .landscapeLeft, .landscapeRight]).rawValue)
            XCTAssertTrue([UIInterfaceOrientation.landscapeLeft.rawValue,
                           UIInterfaceOrientation.landscapeRight.rawValue].contains(policy.interfaceOrientation),
                          "The landscape preview must follow the window the system rotated")
            XCTAssertEqual(rotated.coordinatorID, coordinator, "Orientation replaced the Metal view/coordinator")
            XCTAssertEqual(rotated.viewportWidth, Double(app.frame.width), accuracy: 2)
            XCTAssertEqual(rotated.viewportHeight, Double(app.frame.height), accuracy: 2)
            try assertFullscreenEditorImage(app, canvas, "fullscreen-\(physical.rawValue)")
            try assertNoDevelopment(app, since: before, "fullscreen-display-only-\(physical.rawValue)")
            if physical == .landscapeLeft {
                canvas.pinch(withScale: 1.4, velocity: 1.2)
                let pinched = try waitForViewport(app, "real-pinch-on-rotated-fullscreen") { $0.scale > expectedScale+0.1 }
                expectedScale = pinched.scale
                XCTAssertEqual(pinched.coordinatorID, coordinator)
            }
            capture(app, "editor-fullscreen-physical-\(physical.rawValue)")
        }
        XCUIDevice.shared.orientation = .portrait
        let restored = try waitEditorPresentation(app, "portrait-tools-restored") {
            !$0.fullScreen && $0.finishedPreviewReady
        }
        let coordinator = try XCTUnwrap(zoomed.coordinatorID)
        XCTAssertEqual(restored.stage, portrait.stage); XCTAssertEqual(restored.tool, portrait.tool)
        wait(app.buttons["更多编辑选项"]); wait(app.buttons["色彩"]); wait(histogram)
        let returned = try waitForViewport(app, "portrait-same-coordinator-and-zoom") { abs($0.scale-expectedScale) < 0.01 }
        XCTAssertEqual(returned.coordinatorID, coordinator)
        XCTAssertEqual(canvas.frame.width, portraitFrame.width, accuracy: 1)
        XCTAssertEqual(canvas.frame.height, portraitFrame.height, accuracy: 1)
        try assertNoDevelopment(app, since: before, "portrait-return-display-only")
        capture(app, "editor-portrait-tools-and-zoom-restored")
    }

    private struct CropDraftState {
        var frame: [Double] = []
        var angle = 0.0
        var turns = 0
        var flipH = false
        var flipV = false
        var ratio = ""
        var zoom = 1.0
        var pan = CGSize.zero
        var covered = false
    }

    private func cropDraft(_ app: XCUIApplication) throws -> CropDraftState {
        let element = app.otherElements["crop-canvas"]
        let value = try XCTUnwrap(element.value as? String, "Missing crop canvas diagnostics")
        var state = CropDraftState()
        for field in value.split(separator: ";") {
            let parts = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "frame":
                state.frame = parts[1].split(separator: ",").compactMap { Double($0) }
            case "angle": state.angle = Double(parts[1]) ?? 0
            case "turns": state.turns = Int(parts[1]) ?? 0
            case "flipH": state.flipH = parts[1] == "1"
            case "flipV": state.flipV = parts[1] == "1"
            case "ratio": state.ratio = parts[1]
            case "zoom": state.zoom = Double(parts[1]) ?? 1
            case "pan":
                let values = parts[1].split(separator: ",").compactMap { Double($0) }
                if values.count == 2 { state.pan = CGSize(width: values[0], height: values[1]) }
            case "inside": state.covered = parts[1] == "1"
            default: break
            }
        }
        return state
    }

    @MainActor
    private func openCropEditor(_ app: XCUIApplication) -> XCUIElement {
        let open = app.buttons["crop-open-editor"]
        if !open.exists {
            wait(app.buttons["返回图库"])
            app.buttons["显影后"].tap()
            let crop = app.buttons["裁剪"]
            wait(crop)
            crop.tap()
        }
        wait(open)
        open.tap()
        let canvas = app.otherElements["crop-canvas"]
        wait(canvas)
        return canvas
    }

    @MainActor
    func testCropQuarterTurnPreservesFullFrame() throws {
        continueAfterFailure = false
        let app = editor(fixtureName: quarterTurnFixtureName)
        let original = try waitForViewport(app, "Landscape source is displayed") {
            $0.imageWidth > $0.imageHeight && $0.imageHeight > 0
        }
        let canvas = openCropEditor(app)
        app.buttons["crop-reset"].tap()
        app.buttons["crop-rotate-right"].tap()
        XCTAssertEqual(try cropDraft(app).turns, 1)
        XCTAssertEqual(try cropDraft(app).frame, [0, 0, 1, 1])
        app.buttons["crop-done"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        let finished = try waitForViewport(app, "Portrait result is displayed") {
            $0.imageWidth < $0.imageHeight && $0.imageWidth > 0
        }
        XCTAssertEqual(finished.imageWidth, original.imageHeight, accuracy: 1, "A pure turn must keep the full width")
        XCTAssertEqual(finished.imageHeight, original.imageWidth, accuracy: 1, "A pure turn must keep the full height")
        _ = openCropEditor(app)
        XCTAssertEqual(try cropDraft(app).frame, [0, 0, 1, 1])
    }

    @MainActor
    func testCropOffCenterMirrorPreservesSelectionAndResetCanBeUndone() throws {
        let app = editor(fixtureName: quarterTurnFixtureName)
        let canvas = openCropEditor(app)
        app.buttons["crop-reset"].tap()
        let left = app.otherElements["crop-handle-left"]
        let right = app.otherElements["crop-handle-right"]
        let top = app.otherElements["crop-handle-top"]
        let bottom = app.otherElements["crop-handle-bottom"]
        wait(right)
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: right.frame.midX-app.frame.minX-10, dy: right.frame.midY-app.frame.minY))
        let fullWidth = right.frame.midX-left.frame.midX
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -fullWidth*0.60, dy: 0)))
        let selected = try cropDraft(app)
        XCTAssertEqual(selected.frame[0], 0, accuracy: 0.01)
        XCTAssertEqual(selected.frame[2], 0.40, accuracy: 0.05)

        func sample(_ relativeX: Double) throws -> [Double] {
            let x = left.frame.midX + (right.frame.midX-left.frame.midX)*relativeX
            let y = top.frame.midY + (bottom.frame.midY-top.frame.midY)*0.44
            return try screenshotRGB(app, frame: CGRect(x: x-2, y: y-2, width: 4, height: 4))
        }
        let sourcePixel = try sample(0.38)
        XCTAssertGreaterThan(sourcePixel.reduce(0, +)/3, 0.15, "Use a bright point of the controlled fixture")
        app.buttons["crop-flip-h"].tap()
        let mirrored = try cropDraft(app)
        XCTAssertTrue(mirrored.flipH)
        XCTAssertEqual(mirrored.frame[0], 1-selected.frame[0]-selected.frame[2], accuracy: 0.01)
        XCTAssertEqual(mirrored.frame[2], selected.frame[2], accuracy: 0.01)
        let mirroredPixel = try sample(0.62)
        for (before, after) in zip(sourcePixel, mirroredPixel) {
            XCTAssertEqual(after, before, accuracy: 0.08, "The reflected crop must cover the same picture content")
        }

        app.buttons["crop-reset"].tap()
        XCTAssertEqual(try cropDraft(app).frame, [0, 0, 1, 1])
        let undo = app.buttons["crop-undo"]
        guard undo.isEnabled else { XCTFail("Reset discarded the crop undo history"); return }
        undo.tap()
        XCTAssertEqual(try cropDraft(app).frame, mirrored.frame)
        XCTAssertTrue(try cropDraft(app).flipH)
        app.buttons["crop-cancel"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testCropPanKeepsZoomAndGestureUndoRestoresViewport() throws {
        continueAfterFailure = false
        let app = editor(fixtureName: quarterTurnFixtureName)
        let canvas = openCropEditor(app)
        let fitted = try cropDraft(app)
        let left = app.otherElements["crop-handle-left"]
        let right = app.otherElements["crop-handle-right"]
        let top = app.otherElements["crop-handle-top"]
        let bottom = app.otherElements["crop-handle-bottom"]
        let centerX = (right.frame.midX+left.frame.midX)/2
        let centerY = (top.frame.midY+bottom.frame.midY)/2
        let press = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
            dx: centerX-app.frame.minX, dy: centerY-app.frame.minY))
        let end = press.withOffset(CGVector(dx: (right.frame.midX-left.frame.midX)*0.20, dy: 0))
        press.press(forDuration: 0.05, thenDragTo: end)
        let blocked = try cropDraft(app)
        XCTAssertEqual(blocked.zoom, fitted.zoom, accuracy: 0.001, "A pan at fit must not zoom")
        XCTAssertEqual(blocked.pan, fitted.pan, "A full frame at 1× cannot uncover the picture")

        canvas.pinch(withScale: 2, velocity: 1)
        let pinched = try cropDraft(app)
        XCTAssertGreaterThan(pinched.zoom, 1.25, "A real pinch should zoom the cropped picture")
        XCTAssertEqual(pinched.frame, fitted.frame, "A pinch must keep the crop frame fixed")
        press.press(forDuration: 0.05, thenDragTo: end)
        let panned = try cropDraft(app)
        XCTAssertGreaterThan(panned.pan.width-pinched.pan.width, 0.05)
        XCTAssertEqual(panned.zoom, pinched.zoom, accuracy: 0.001, "Panning changed the optical zoom")
        XCTAssertEqual(panned.frame, fitted.frame)

        let undo = app.buttons["crop-undo"]
        undo.tap()
        let afterPanUndo = try cropDraft(app)
        XCTAssertEqual(afterPanUndo.zoom, pinched.zoom, accuracy: 0.001)
        XCTAssertEqual(afterPanUndo.pan, pinched.pan, "First undo must reverse the pan")
        undo.tap()
        let afterPinchUndo = try cropDraft(app)
        XCTAssertEqual(afterPinchUndo.zoom, fitted.zoom, accuracy: 0.001)
        XCTAssertEqual(afterPinchUndo.pan, fitted.pan, "Second undo must reverse the pinch")
    }

    @MainActor
    func testStraightenedPortraitCropReachesBeyondLandscapeInscribedCanvas() throws {
        struct SavedCrop: Decodable {
            let cropAspect: String
            let post: [Double]
            let postPose: [Double]
        }
        continueAfterFailure = false
        let app = editor(fixtureName: quarterTurnFixtureName, postCropRegression: true)
        let canvas = openCropEditor(app)
        app.buttons["crop-reset"].tap()
        let ratio = app.buttons["crop-ratio-twoThree"]
        let ratios = app.scrollViews.containing(.button, identifier: "crop-ratio-twoThree").firstMatch
        for _ in 0..<3 where !ratio.isHittable { ratios.swipeLeft() }
        ratio.tap()
        app.sliders["旋转"].adjust(toNormalizedSliderPosition: 0.60)
        let straightened = try cropDraft(app)
        XCTAssertEqual(straightened.ratio, "twoThree")
        XCTAssertEqual(straightened.angle, 16, accuracy: 5, "Use a moderate straightening angle")

        let left = app.otherElements["crop-handle-left"]
        let right = app.otherElements["crop-handle-right"]
        let top = app.otherElements["crop-handle-top"]
        let bottom = app.otherElements["crop-handle-bottom"]
        func selection() -> CGRect {
            CGRect(x: left.frame.midX, y: top.frame.midY, width: right.frame.midX-left.frame.midX,
                   height: bottom.frame.midY-top.frame.midY)
        }
        func center(_ point: CGPoint) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(
                dx: point.x-app.frame.minX, dy: point.y-app.frame.minY))
        }
        func dragBottom(_ dy: CGFloat) {
            let start = center(CGPoint(x: bottom.frame.midX, y: bottom.frame.midY))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)))
        }
        func sample(_ crop: CGRect, x: Double, y: Double) throws -> [Double] {
            try screenshotRGB(app, frame: CGRect(x: crop.minX+crop.width*x-2, y: crop.minY+crop.height*y-2,
                                                width: 4, height: 4))
        }
        let startingHeight = selection().height
        dragBottom(-startingHeight*0.16)
        let smaller = selection()
        dragBottom(startingHeight*0.31)
        let enlarged = selection()
        XCTAssertGreaterThan(enlarged.height, smaller.height+startingHeight*0.1)
        XCTAssertEqual(enlarged.width/enlarged.height, 2.0/3, accuracy: 0.015)
        let enlargedDraft = try cropDraft(app)
        XCTAssertTrue(enlargedDraft.covered, "The enlarged frame must remain on the rotated photo")

        let middle = center(CGPoint(x: enlarged.midX, y: enlarged.midY))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 32, dy: -16)))
        let panned = try cropDraft(app)
        XCTAssertGreaterThan(hypot(panned.pan.width-enlargedDraft.pan.width,
                                   panned.pan.height-enlargedDraft.pan.height), 0.02,
                             "The photo should have room to move diagonally in the larger crop")
        XCTAssertTrue(panned.covered, "The diagonal pan must preserve all four selected corners")
        XCTAssertEqual(panned.frame, enlargedDraft.frame, "Panning must preserve the crop frame")
        let displayed = selection()
        for x in [0.06, 0.94] { for y in [0.04, 0.96] {
            let color = try sample(displayed, x: x, y: y)
            XCTAssertGreaterThan(color.reduce(0, +)/3, 0.055, "An inside corner exposed black")
        } }
        let pixels = try [sample(displayed, x: 0.26, y: 0.42), sample(displayed, x: 0.74, y: 0.58)]

        app.buttons["crop-done"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        let observed = app.otherElements["editor-experiment-geometry-state"]
        wait(observed)
        let value = try XCTUnwrap(observed.value as? String)
        let saved = try JSONDecoder().decode(SavedCrop.self, from: Data(value.utf8))
        XCTAssertEqual(saved.cropAspect, "2:3")
        XCTAssertEqual(saved.postPose[0], panned.angle, accuracy: 0.1)
        print("FILMSIM_ROTATED_CROP_POST frame=\(saved.post) angle=\(saved.postPose[0])")
        XCTAssertGreaterThan(saved.post[3], 1.04, "The saved portrait crop is still capped at the old landscape inscribed height")
        let finished = try waitForViewport(app, "Portrait crop is shown in the actual editor preview") {
            $0.imageWidth > 0 && $0.imageHeight > $0.imageWidth
        }
        // Check the real preview size against the saved crop and the 1536×1024
        // fixture scan. At this angle, height limits the landscape canvas.
        let angle = abs(saved.postPose[0]) * Double.pi/180
        let inscribedHeight = 1024/(1.5*sin(angle)+cos(angle))
        XCTAssertEqual(finished.imageHeight, (inscribedHeight*saved.post[3]).rounded(), accuracy: 1)
        XCTAssertEqual(finished.imageWidth/finished.imageHeight, 2.0/3, accuracy: 0.003)

        _ = openCropEditor(app)
        let reopened = try cropDraft(app)
        XCTAssertEqual(reopened.ratio, "twoThree")
        XCTAssertEqual(reopened.angle, panned.angle, accuracy: 0.1)
        XCTAssertTrue(reopened.covered)
        let restored = selection()
        let restoredPixels = try [sample(restored, x: 0.26, y: 0.42), sample(restored, x: 0.74, y: 0.58)]
        for (before, after) in zip(pixels, restoredPixels) {
            for (channelBefore, channelAfter) in zip(before, after) {
                XCTAssertEqual(channelAfter, channelBefore, accuracy: 0.08, "Reopening changed the visible source selection")
            }
        }
    }

    @MainActor
    func testCropCustomRatioStaysExactAndEditableAfterReopening() throws {
        struct SavedCrop: Decodable {
            let cropAspect: String
            let post: [Double]
        }
        continueAfterFailure = false
        let app = editor(fixtureName: quarterTurnFixtureName, postCropRegression: true)
        let canvas = openCropEditor(app)
        app.buttons["crop-reset"].tap()
        let custom = app.buttons["crop-ratio-custom"]
        let fields = (width: app.textFields["crop-custom-width"], height: app.textFields["crop-custom-height"])
        let apply = app.buttons["crop-custom-apply"]

        func openCustom() {
            let ratios = app.scrollViews.containing(.button, identifier: "crop-ratio-custom").firstMatch
            for _ in 0..<3 where !custom.isHittable { ratios.swipeLeft() }
            XCTAssertTrue(custom.isHittable, "The custom option must be reachable in the ratio selector")
            custom.tap()
            wait(fields.width)
            wait(fields.height)
        }
        func set(_ field: XCUIElement, to text: String) throws {
            let previous = try XCTUnwrap(field.value as? String)
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + text)
            XCTAssertEqual(field.value as? String, text)
        }
        func checkFrame(_ expected: Double) throws {
            let draft = try cropDraft(app)
            XCTAssertEqual(draft.ratio, "custom")
            XCTAssertEqual(draft.frame.count, 4)
            XCTAssertEqual(draft.frame[2]/draft.frame[3]*1.5, expected, accuracy: 0.0001)
            let left = app.otherElements["crop-handle-left"].frame.midX
            let right = app.otherElements["crop-handle-right"].frame.midX
            let top = app.otherElements["crop-handle-top"].frame.midY
            let bottom = app.otherElements["crop-handle-bottom"].frame.midY
            // Handle frames are rounded to screen pixels.
            XCTAssertGreaterThan(bottom-top, 0)
            XCTAssertEqual(right-left, (bottom-top)*expected, accuracy: 1)
        }
        func commit(_ width: Int, _ height: Int) throws {
            app.buttons["crop-done"].tap()
            XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
            let observed = app.otherElements["editor-experiment-geometry-state"]
            wait(observed)
            let value = try XCTUnwrap(observed.value as? String)
            let saved = try JSONDecoder().decode(SavedCrop.self, from: Data(value.utf8))
            XCTAssertEqual(saved.cropAspect, "\(width)/\(height)", "Saving must preserve a distinct custom ratio")
            XCTAssertEqual(saved.post.count, 4)
            XCTAssertEqual(saved.post[2]/saved.post[3]*1.5, Double(width)/Double(height), accuracy: 1e-9)
        }

        openCustom()
        try set(fields.width, to: "1")
        try set(fields.height, to: "99")
        XCTAssertTrue(apply.isHittable, "The keyboard must leave Apply reachable")
        apply.tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        try checkFrame(1.0/99)
        try commit(1, 99)

        _ = openCropEditor(app)
        try checkFrame(1.0/99)
        openCustom()
        XCTAssertEqual(fields.width.value as? String, "1")
        XCTAssertEqual(fields.height.value as? String, "99")
        try set(fields.width, to: "23")
        try set(fields.height, to: "29")
        XCTAssertTrue(apply.isHittable)
        apply.tap()
        XCTAssertTrue(apply.waitForNonExistence(timeout: 10))
        try checkFrame(23.0/29)
        try commit(23, 29)
    }

    @MainActor
    func testCropEditorRatiosRotationFlipUndoCancelAndCommit() throws {
        continueAfterFailure = false
        // The editor experiment opens the fixture photo directly.
        let app = editor()
        XCTAssertTrue(app.buttons["返回图库"].waitForExistence(timeout: 30))
        sleep(2)
        app.buttons["显影后"].tap()
        wait(app.buttons["裁剪"])
        app.buttons["裁剪"].tap()
        wait(app.buttons["crop-open-editor"])
        app.buttons["crop-open-editor"].tap()
        let canvas = app.otherElements["crop-canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 25))
        capture(app, "crop-editor-open")
        app.buttons["crop-reset"].tap()
        XCTAssertEqual(try cropDraft(app).frame, [0, 0, 1, 1], "Reset must restore the full frame")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "crop-ratio-")).count, 12,
                       "Every ratio choice must be present")

        // A locked ratio survives a corner drag.
        app.buttons["crop-ratio-oneOne"].tap()
        sleep(1)
        let locked = try cropDraft(app)
        XCTAssertEqual(locked.ratio, "oneOne")
        let handle = app.otherElements["crop-handle-bottomRight"]
        XCTAssertTrue(handle.exists)
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -70, dy: -50)))
        sleep(1)
        let resized = try cropDraft(app)
        XCTAssertLessThan(abs(resized.frame[0]-locked.frame[0]), 0.01)
        XCTAssertLessThan(abs((resized.frame[2]/resized.frame[3]) - (locked.frame[2]/locked.frame[3])), 0.01,
                          "A locked ratio changed while resizing")
        XCTAssertLessThan(resized.frame[2], locked.frame[2], "The corner drag did not resize the frame")

        // Angle, quarter turn and mirror all reach the draft.
        let slider = app.sliders["旋转"]
        slider.adjust(toNormalizedSliderPosition: 0.7)
        sleep(1)
        let rotated = try cropDraft(app)
        XCTAssertNotEqual(rotated.angle, 0, "The angle slider did not reach the draft")
        app.buttons["crop-rotate-right"].tap()
        sleep(1)
        let turned = try cropDraft(app)
        XCTAssertEqual(turned.turns, 1, "The quarter turn did not reach the draft")
        XCTAssertEqual(turned.ratio, "oneOne")
        XCTAssertLessThan(abs(turned.frame[2]-rotated.frame[3]), 0.01, "The frame did not turn with the canvas")
        app.buttons["crop-flip-h"].tap()
        sleep(1)
        XCTAssertTrue(try cropDraft(app).flipH)
        app.buttons["crop-undo"].tap()
        sleep(1)
        XCTAssertFalse(try cropDraft(app).flipH, "Undo did not revert the mirror")
        app.buttons["crop-undo"].tap()
        sleep(1)
        XCTAssertEqual(try cropDraft(app).turns, 0, "Undo did not revert the quarter turn")

        // Cancel leaves the editor without applying anything.
        app.buttons["crop-cancel"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        wait(app.buttons["crop-open-editor"])
        capture(app, "crop-editor-cancelled")

        // Commit a 4:5 crop, reopen and confirm it persisted.
        app.buttons["crop-open-editor"].tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        app.buttons["crop-reset"].tap()
        app.buttons["crop-ratio-fourFive"].tap()
        sleep(1)
        let chosen = try cropDraft(app)
        app.buttons["crop-done"].tap()
        XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
        wait(app.buttons["crop-open-editor"])
        app.buttons["crop-open-editor"].tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        let reopened = try cropDraft(app)
        XCTAssertEqual(reopened.ratio, "fourFive")
        for index in 0..<4 {
            XCTAssertEqual(reopened.frame[index], chosen.frame[index], accuracy: 0.02,
                           "The committed crop was not restored")
        }
        XCTAssertEqual(reopened.angle, 0, accuracy: 0.2)
        capture(app, "crop-editor-reopened")
        app.buttons["crop-cancel"].tap()
    }

    @MainActor
    func testPreviewPinchPanBoundaries() throws {
        continueAfterFailure = false
        let app = editor(previewToolsRegression:true)
        let before = try waitForLifecyclePreview(app)
        try logLifecycle("viewport-before-gestures",before)
        let canvas = app.descendants(matching:.any).matching(identifier:"preview-canvas").firstMatch
        wait(canvas)
        let fitted = try viewportSnapshot(app)
        XCTAssertEqual(fitted.scale,1,accuracy:0.001)
        XCTAssertEqual(fitted.offsetX,0,accuracy:0.01); XCTAssertEqual(fitted.offsetY,0,accuracy:0.01)
        capture(app,"preview-fit-before-pinch")
        canvas.pinch(withScale:2,velocity:1.2)
        _ = try waitForViewport(app,"real-pinch-out") { $0.scale > 1.4 && $0.scale <= 8 }
        capture(app,"preview-real-pinch-out")
        func pan(to positive: Bool) {
            let start = canvas.coordinate(withNormalizedOffset:CGVector(dx:positive ? 0.3 : 0.7,dy:positive ? 0.3 : 0.7))
            let end = canvas.coordinate(withNormalizedOffset:CGVector(dx:positive ? 0.9 : 0.1,dy:positive ? 0.9 : 0.1))
            for _ in 0..<4 { start.press(forDuration:0.05,thenDragTo:end) }
        }
        func assertBoundary(_ state: PreviewViewportSnapshot,positive: Bool) {
            XCTAssertLessThanOrEqual(abs(state.offsetX),state.limitX+0.5)
            XCTAssertLessThanOrEqual(abs(state.offsetY),state.limitY+0.5)
            XCTAssertEqual(state.offsetX,positive ? state.limitX : -state.limitX,accuracy:3,"Horizontal pan escaped/stopped short of the image edge")
            XCTAssertEqual(state.offsetY,positive ? state.limitY : -state.limitY,accuracy:3,"Vertical pan escaped/stopped short of the image edge")
        }
        pan(to:true)
        let positive = try viewportSnapshot(app); assertBoundary(positive,positive:true)
        capture(app,"preview-pan-positive-boundary")
        pan(to:false)
        let negative = try viewportSnapshot(app); assertBoundary(negative,positive:false)
        capture(app,"preview-pan-negative-boundary")
        canvas.pinch(withScale:0.3,velocity:-1.2)
        _ = try waitForViewport(app,"real-pinch-in-to-fit") { abs($0.scale-1)<0.01 && abs($0.offsetX)<0.1 && abs($0.offsetY)<0.1 }
        canvas.doubleTap()
        _ = try waitForViewport(app,"double-tap-zoom") { abs($0.scale-2.5)<0.01 }
        canvas.doubleTap()
        _ = try waitForViewport(app,"double-tap-reset-fit") { abs($0.scale-1)<0.01 && abs($0.offsetX)<0.1 && abs($0.offsetY)<0.1 }
        try assertNoDevelopment(app,since:before,"zoom-pan-reset-display-only")

    }

    @MainActor
    func testHistogramMenuPlacementZoomAndControlCenter() throws {
        continueAfterFailure = false
        let app = editor(previewToolsRegression:true)
        let before = try waitForLifecyclePreview(app)
        try logLifecycle("histogram-before-menu",before)
        let canvas = app.descendants(matching:.any).matching(identifier:"preview-canvas").firstMatch
        wait(canvas)
        let histogram = app.descendants(matching:.any).matching(identifier:"preview-histogram").firstMatch
        XCTAssertFalse(histogram.exists,"The isolated preview experiment must start with histogram hidden")
        app.buttons["editor-more-options"].tap()
        let show = app.buttons["editor-histogram-toggle"]
        wait(show); XCTAssertEqual(show.label,"显示直方图"); show.tap()
        wait(histogram)
        let calculated = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            let value = histogram.value as? String ?? ""
            return value.contains("samples=") && value.contains("checksum=") && !value.contains("samples=0;")
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[calculated],timeout:15),.completed,"Histogram has no measured texture samples")
        let checksum = try XCTUnwrap(histogram.value as? String)
        print("FILMSIM_HISTOGRAM measured \(checksum)")
        let frame = histogram.frame
        XCTAssertGreaterThanOrEqual(frame.minX,canvas.frame.midX,"Histogram is not on the preview's right half")
        XCTAssertLessThanOrEqual(frame.maxX,canvas.frame.maxX+1)
        XCTAssertGreaterThanOrEqual(frame.minY,canvas.frame.minY-1)
        XCTAssertLessThanOrEqual(frame.minY,canvas.frame.minY+25,"Histogram is not at the preview's top edge")
        XCTAssertLessThanOrEqual(frame.height,100)
        capture(app,"histogram-visible-top-right")
        canvas.pinch(withScale:2,velocity:1.2)
        _ = try waitForViewport(app,"histogram-stays-fixed-during-zoom") { $0.scale > 1.4 }
        let centre = canvas.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.6))
        centre.press(forDuration:0.05,thenDragTo:canvas.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.8)))
        XCTAssertEqual(histogram.frame.minX,frame.minX,accuracy:0.5)
        XCTAssertEqual(histogram.frame.minY,frame.minY,accuracy:0.5)
        XCTAssertEqual(histogram.value as? String,checksum,"Viewport zoom changed whole-image histogram statistics")
        try assertNoDevelopment(app,since:before,"histogram-and-zoom-display-only")
        let viewportBeforePanel = try viewportSnapshot(app)
        let top = app.coordinate(withNormalizedOffset:CGVector(dx:0.98,dy:0.005))
        top.press(forDuration:0.05,thenDragTo:app.coordinate(withNormalizedOffset:CGVector(dx:0.98,dy:0.72)))
        Thread.sleep(forTimeInterval:0.6)
        let panel = XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        panel.name = "zoom-histogram-real-control-center"; panel.lifetime = .keepAlways; add(panel)
        let springboard = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        springboard.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.84))
            .press(forDuration:0.05,thenDragTo:springboard.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.20)))
        let returned = try waitForLifecyclePreview(app)
        XCTAssertGreaterThan(returned.inactiveCount,before.inactiveCount)
        XCTAssertEqual(returned.releases,before.releases,"Control Center released photo caches")
        try assertNoDevelopment(app,since:before,"zoom-histogram-control-center-return")
        let viewportAfterPanel = try viewportSnapshot(app)
        XCTAssertEqual(viewportAfterPanel.scale,viewportBeforePanel.scale,accuracy:0.01)
        XCTAssertEqual(viewportAfterPanel.offsetX,viewportBeforePanel.offsetX,accuracy:0.5)
        XCTAssertEqual(viewportAfterPanel.offsetY,viewportBeforePanel.offsetY,accuracy:0.5)
        capture(app,"histogram-and-viewport-retained-after-system-panel")
        app.buttons["editor-more-options"].tap()
        let hide = app.buttons["editor-histogram-toggle"]
        wait(hide); XCTAssertEqual(hide.label,"隐藏直方图"); hide.tap()
        XCTAssertTrue(histogram.waitForNonExistence(timeout:10),"Menu did not hide the histogram")
        try assertNoDevelopment(app,since:before,"histogram-hidden-display-only")
        capture(app,"histogram-hidden-from-menu")
    }

    private struct LibraryDeletionState: Decodable {
        struct Record: Decodable { let id: String; let filename: String }
        struct Audit: Decodable {
            let persistedIDs: [String]
            let sourcesExistingIDs: [String]
            let thumbnailsExistingIDs: [String]
            let fixtureFilesIntact: Bool
            let protectedExportIntact: Bool
            let defaultLibraryIntact: Bool
            let passed: Bool
        }
        let ready: Bool
        let root: String
        let records: [Record]
        let liveIDs: [String]
        let pickedIDs: [String]
        let selection: String?
        let isSelecting: Bool
        let isDeleting: Bool
        let busy: Bool
        let auditVersion: Int
        let audit: Audit?
        let error: String?
    }

    @MainActor
    private func libraryDeletionExperiment(_ name: String, orientationRegression: Bool = false) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier:bundleIdentifier)
        app.launchArguments = ["--filmsim-library-deletion-experiment",name]
        if orientationRegression { app.launchArguments.append("--filmsim-orientation-regression") }
        app.launch()
        return app
    }

    @MainActor
    private func deletionState(_ app: XCUIApplication) throws -> LibraryDeletionState {
        let observed = app.otherElements["library-deletion-experiment-state"]
        guard observed.exists,let text = observed.value as? String else { throw LifecycleObservationError.unavailable }
        return try JSONDecoder().decode(LibraryDeletionState.self,from:Data(text.utf8))
    }

    @MainActor
    private func waitDeletionState(_ app: XCUIApplication,_ message: String,
                                  matches: @escaping (LibraryDeletionState) -> Bool) throws -> LibraryDeletionState {
        let expected = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in
            guard let state = try? self.deletionState(app) else { return false }
            return matches(state)
        },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[expected],timeout:30),.completed,message)
        let text = try XCTUnwrap(app.otherElements["library-deletion-experiment-state"].value as? String)
        print("FILMSIM_LIBRARY_DELETION \(message) \(text)")
        return try deletionState(app)
    }

    @MainActor
    private func auditDeletionState(_ app: XCUIApplication,expectedIDs: [String],_ label: String) throws -> LibraryDeletionState {
        let version = try deletionState(app).auditVersion
        app.buttons["library-deletion-experiment-audit"].tap()
        let state = try waitDeletionState(app,label) { $0.auditVersion > version && !$0.busy && $0.audit?.passed == true }
        let audit = try XCTUnwrap(state.audit)
        XCTAssertEqual(state.liveIDs,expectedIDs.sorted(),"UI records differ from expected committed deletion")
        XCTAssertEqual(audit.persistedIDs,expectedIDs.sorted(),"library.json did not commit the deletion")
        XCTAssertEqual(audit.sourcesExistingIDs,expectedIDs.sorted(),"Original copies missing or deleted files survived")
        XCTAssertEqual(audit.thumbnailsExistingIDs,expectedIDs.sorted(),"Thumbnail copies missing or deleted files survived")
        XCTAssertTrue(audit.fixtureFilesIntact,"External source fixtures were modified or deleted")
        XCTAssertTrue(audit.protectedExportIntact,"Deleting library records touched exported files")
        XCTAssertTrue(audit.defaultLibraryIntact,"Normal Simulator library was touched by the isolated regression")
        XCTAssertNil(state.error)
        return state
    }

    @MainActor
    private func usableDeletionCancel(_ alert: XCUIElement) -> XCUIElement? {
        alert.buttons.allElementsBoundByIndex.first {
            ($0.identifier == "library-delete-cancel" || $0.label == "取消") && $0.isHittable
        }
    }

    @MainActor
    private func deletionAlert(_ app: XCUIApplication) -> XCUIElement {
        let alert = app.alerts.firstMatch
        wait(alert)
        print("FILMSIM_DELETE_ALERT_AX \(alert.debugDescription)")
        for button in alert.buttons.allElementsBoundByIndex {
            print("FILMSIM_DELETE_ALERT_BUTTON id=\(button.identifier) label=\(button.label) frame=\(button.frame) hittable=\(button.isHittable)")
        }
        let usable = XCTNSPredicateExpectation(predicate:NSPredicate { _,_ in self.usableDeletionCancel(alert) != nil },object:nil)
        XCTAssertEqual(XCTWaiter.wait(for:[usable],timeout:10),.completed,
                       "The standard deletion alert must show a usable Cancel button")
        XCTAssertEqual(alert.frame.midX,app.frame.midX,accuracy:5,"Deletion alert is not centered horizontally")
        XCTAssertEqual(alert.frame.midY,app.frame.midY,accuracy:70,"Deletion alert is not centered vertically")
        return alert
    }

    @MainActor
    private func cancelDeletionConfirmation(_ app: XCUIApplication) {
        let alert = deletionAlert(app)
        guard let cancel = usableDeletionCancel(alert) else { XCTFail("Cancel is not hittable"); return }
        cancel.tap()
    }

    @MainActor
    func testLibrarySingleDeletionCancelCommitAndReload() throws {
        continueAfterFailure = false
        let name = "FilmSimLibraryDeletionExperiment-"+UUID().uuidString
        var app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let initial = try waitDeletionState(app,"single-delete-isolated-ready") { $0.ready && !$0.busy && $0.liveIDs.count == 3 }
        XCTAssertTrue(initial.root.contains("CoreSimulator") && initial.root.contains(name) && initial.root.hasSuffix("/Library"))
        XCTAssertEqual(initial.records.count,3)
        let first = try XCTUnwrap(initial.records.first)
        XCTAssertEqual(initial.selection,first.id,"Experiment must exercise deletion of the selected item")
        let cell = app.buttons["library-photo-"+first.id]
        wait(cell)
        capture(app,"single-deletion-three-private-photos-before")
        cell.press(forDuration:1)
        let remove = app.buttons["library-delete-photo"]
        wait(remove); remove.tap()
        let firstAlert = deletionAlert(app)
        wait(firstAlert.buttons.matching(identifier:"library-delete-confirm").firstMatch)
        XCTAssertTrue(app.staticTexts["仅删除 FilmSim 内的照片副本和编辑记录。"].exists)
        capture(app,"single-deletion-real-confirmation-cancel")
        cancelDeletionConfirmation(app)
        let cancelled = try auditDeletionState(app,expectedIDs:initial.liveIDs,"single-delete-cancel-keeps-all-files")
        XCTAssertEqual(cancelled.selection,first.id,"Cancelling deletion cleared the selected photo")
        XCTAssertTrue(cell.exists)
        cell.press(forDuration:1)
        wait(remove); remove.tap()
        let confirm = deletionAlert(app).buttons.matching(identifier:"library-delete-confirm").firstMatch
        wait(confirm); XCTAssertEqual(confirm.label,"删除 1 张照片"); confirm.tap()
        let remaining = initial.liveIDs.filter { $0 != first.id }
        _ = try waitDeletionState(app,"single-delete-committed-ui") { !$0.busy && $0.liveIDs == remaining.sorted() }
        XCTAssertFalse(cell.exists,"The deleted cell remained in the real library grid")
        let deleted = try auditDeletionState(app,expectedIDs:remaining,"single-delete-source-thumbnail-and-metadata-committed")
        XCTAssertNil(deleted.selection,"Deleting the current photo left a dangling selection")
        XCTAssertFalse(deleted.pickedIDs.contains(first.id))
        capture(app,"single-deletion-two-private-photos-after")
        app.terminate(); app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let reloaded = try waitDeletionState(app,"single-delete-relaunch-same-private-library") { $0.ready && !$0.busy }
        XCTAssertEqual(reloaded.liveIDs,remaining.sorted(),"Relaunch resurrected the deleted metadata record")
        _ = try auditDeletionState(app,expectedIDs:remaining,"single-delete-reloaded-disk-verified")
        capture(app,"single-deletion-relaunch-keeps-two")
    }

    @MainActor
    func testLibraryBatchDeletionCancelCommitAndEmptyReload() throws {
        continueAfterFailure = false
        let name = "FilmSimLibraryDeletionExperiment-"+UUID().uuidString
        var app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let initial = try waitDeletionState(app,"batch-delete-isolated-ready") { $0.ready && !$0.busy && $0.liveIDs.count == 3 }
        XCTAssertTrue(initial.root.contains("CoreSimulator") && initial.root.contains(name) && initial.root.hasSuffix("/Library"))
        XCTAssertFalse(app.buttons["选择"].exists,"Normal gallery header still exposes the removed Select button")
        XCTAssertFalse(app.buttons["取消"].exists)
        let first = try XCTUnwrap(initial.records.first)
        let cell = app.buttons["library-photo-"+first.id]
        wait(cell)
        cell.press(forDuration:1)
        let select = app.buttons["选择照片"]
        wait(select); select.tap()
        let contextSelected = try waitDeletionState(app,"batch-context-menu-selects-photo") {
            $0.isSelecting && $0.pickedIDs == [first.id]
        }
        XCTAssertEqual(contextSelected.liveIDs,initial.liveIDs)
        wait(app.buttons["取消"])
        let remove = app.buttons["library-delete-selected"]
        wait(remove); XCTAssertTrue(remove.isEnabled)
        cell.tap()
        _ = try waitDeletionState(app,"batch-context-selection-can-clear-picks") { $0.isSelecting && $0.pickedIDs.isEmpty }
        wait(remove); XCTAssertFalse(remove.isEnabled,"Batch deletion was enabled without a selection")
        app.buttons["全选"].tap()
        let selected = try waitDeletionState(app,"batch-real-select-all") { $0.pickedIDs.count == 3 && $0.isSelecting }
        XCTAssertEqual(selected.pickedIDs,initial.liveIDs)
        XCTAssertTrue(remove.isEnabled)
        remove.tap()
        let firstAlert = deletionAlert(app)
        wait(firstAlert.buttons.matching(identifier:"library-delete-confirm").firstMatch)
        capture(app,"batch-deletion-real-confirmation-cancel"); cancelDeletionConfirmation(app)
        let cancelled = try auditDeletionState(app,expectedIDs:initial.liveIDs,"batch-cancel-keeps-all-files-and-metadata")
        XCTAssertEqual(cancelled.pickedIDs,initial.liveIDs,"Cancel changed the user's batch selection")
        remove.tap()
        let confirm = deletionAlert(app).buttons.matching(identifier:"library-delete-confirm").firstMatch
        wait(confirm); XCTAssertEqual(confirm.label,"删除 3 张照片"); confirm.tap()
        let committed = try waitDeletionState(app,"batch-delete-empty-ui") { !$0.busy && $0.liveIDs.isEmpty }
        XCTAssertTrue(committed.pickedIDs.isEmpty)
        XCTAssertNil(committed.selection)
        XCTAssertFalse(committed.isSelecting)
        wait(app.staticTexts["暂无照片"])
        wait(app.buttons["library-camera"])
        XCTAssertLessThan(app.buttons["library-camera"].frame.maxX,app.buttons["library-add-photo"].frame.minX,
                          "The empty gallery lost its direct camera entry")
        XCTAssertFalse(app.buttons["选择"].exists)
        XCTAssertFalse(app.buttons["取消"].exists)
        _ = try auditDeletionState(app,expectedIDs:[],"batch-delete-all-owned-files-and-metadata-committed")
        capture(app,"batch-deletion-private-library-empty")
        app.terminate(); app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let reloaded = try waitDeletionState(app,"batch-delete-relaunch-stays-empty") { $0.ready && !$0.busy }
        XCTAssertTrue(reloaded.liveIDs.isEmpty,"Relaunch recreated deleted fixture imports")
        _ = try auditDeletionState(app,expectedIDs:[],"batch-delete-empty-disk-reloaded-verified")
        capture(app,"batch-deletion-relaunch-keeps-empty-library")
    }

    @MainActor
    func testLibraryErrorAndDeletionAlertsCoexist() throws {
        continueAfterFailure = false
        let name = "FilmSimLibraryDeletionExperiment-"+UUID().uuidString
        let app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let initial = try waitDeletionState(app,"two-alerts-private-library-ready") { $0.ready && !$0.busy && $0.liveIDs.count == 3 }
        func showAndDismissError(_ label: String) {
            app.buttons["library-deletion-experiment-error"].tap()
            let alert = app.alerts.firstMatch
            wait(alert)
            XCTAssertTrue(alert.staticTexts["操作未完成"].exists,"Existing root error alert was replaced by the deletion alert")
            XCTAssertTrue(alert.staticTexts["隔离照片库错误提示回归"].exists,"Real session.error did not reach the root alert")
            let dismiss = alert.buttons["知道了"]
            XCTAssertTrue(dismiss.exists && dismiss.isHittable)
            capture(app,label)
            dismiss.tap()
        }
        showAndDismissError("normal-error-alert-before-deletion-confirmation")
        _ = try waitDeletionState(app,"first-error-alert-dismissed") { $0.error == nil && !$0.busy }
        let first = try XCTUnwrap(initial.records.first)
        app.buttons["library-photo-"+first.id].press(forDuration:1)
        let remove = app.buttons["library-delete-photo"]
        wait(remove); remove.tap()
        let alert = deletionAlert(app)
        XCTAssertTrue(alert.buttons["删除 1 张照片"].exists)
        capture(app,"standard-delete-alert-after-normal-error-alert")
        cancelDeletionConfirmation(app)
        _ = try auditDeletionState(app,expectedIDs:initial.liveIDs,"delete-alert-after-error-cancel-keeps-library")
        showAndDismissError("normal-error-alert-after-deletion-confirmation")
        _ = try waitDeletionState(app,"second-error-alert-dismissed") { $0.error == nil && !$0.busy }
        _ = try auditDeletionState(app,expectedIDs:initial.liveIDs,"two-root-alerts-both-work-without-deletion")
    }

    /// The export process and its success are one full-screen page, not the
    /// former compact progress card plus toast. The page keeps its status above
    /// a deliberately empty bottom band reserved for the future AdMob unit.
    @MainActor
    func testExportProgressAndSuccessUseFullScreenPageWithReservedFooter() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let name = "FilmSimLibraryDeletionExperiment-" + UUID().uuidString
        let app = libraryDeletionExperiment(name)
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let initial = try waitDeletionState(app, "export-page-private-library-ready") {
            $0.ready && !$0.busy && $0.liveIDs.count == 3
        }
        // Export all three photos; if the tiny batch is still running after
        // the sheet dismissal, also assert the live process affordances.
        let first = try XCTUnwrap(initial.records.first)
        let firstCell = app.buttons["library-photo-" + first.id]
        wait(firstCell)
        firstCell.press(forDuration: 1)
        let select = app.buttons["选择照片"]
        wait(select); select.tap()
        _ = try waitDeletionState(app, "export-page-context-selection") {
            $0.isSelecting && $0.pickedIDs == [first.id]
        }
        app.buttons["全选"].tap()
        _ = try waitDeletionState(app, "export-page-all-selected") {
            $0.pickedIDs.count == 3 && $0.isSelecting
        }
        app.buttons["导出"].tap()
        let quality = app.sliders["图像质量"]
        wait(quality)
        let confirm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "导出 3 张照片")).firstMatch
        wait(confirm); confirm.tap()

        // Read the title as the first query after confirming: the short
        // synthetic batch may already have completed, so the process
        // assertions only run when this genuinely catches it running. The
        // persistent success page below is always fully verified.
        let pageTitle = app.staticTexts["export-page-title"]
        wait(pageTitle, timeout: 15)
        let caughtProcess = pageTitle.label == "正在导出"
        if caughtProcess {
            XCTAssertTrue(app.staticTexts["export-page-phase"].exists,
                          "The process page lost its current-stage label")
            XCTAssertTrue(app.buttons["export-page-cancel"].exists,
                          "The process page lost its cancel action")
            XCTAssertTrue(app.descendants(matching: .any)
                .matching(identifier: "export-page-progress").firstMatch.exists,
                          "The process page lost its progress indicator")
            XCTAssertFalse(pageTitle.label.contains("成功"), "Process page announced success too early")
            capture(app, "export-page-process-full-screen")
        }
        let page = app.descendants(matching: .any).matching(identifier: "export-page").firstMatch
        wait(page, timeout: 15)
        XCTAssertEqual(page.frame.minX, app.frame.minX, accuracy: 1)
        XCTAssertEqual(page.frame.width, app.frame.width, accuracy: 1)
        XCTAssertGreaterThan(page.frame.height, app.frame.height * 0.75,
                             "Export status became a partial-height popup instead of a page")
        XCTAssertFalse(app.buttons["library-add-photo"].isHittable,
                       "The library remained interactive behind the export page")
        let success = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "导出成功"), object: pageTitle)
        XCTAssertEqual(XCTWaiter.wait(for: [success], timeout: 120), .completed,
                       "Export page never presented its success state")
        let successStatus = app.staticTexts["export-page-status"]
        wait(successStatus)
        XCTAssertEqual(successStatus.label, "已存到相册 3 张照片",
                       "Success page did not report the confirmed album saves")
        let done = app.buttons["export-page-done"]
        wait(done)
        XCTAssertTrue(done.isHittable, "The success page cannot be dismissed")
        let successFrame = app.descendants(matching: .any)
            .matching(identifier: "export-page").firstMatch.frame
        let reserved = successFrame.maxY - done.frame.maxY
        XCTAssertGreaterThan(reserved, 240,
                             "The status area does not leave a large bottom ad band reserved")
        let footerRGB = try screenshotRGB(app, frame: CGRect(x: successFrame.midX - 40,
            y: successFrame.maxY - 64, width: 80, height: 24))
        for channel in footerRGB {
            XCTAssertEqual(channel, 0.075, accuracy: 0.03,
                           "Reserved AdMob band is not empty page background: \(footerRGB)")
        }
        print("FILMSIM_EXPORT_PAGE success frame=\(successFrame) done=\(done.frame) reserved=\(reserved) footerRGB=\(footerRGB) caughtProcess=\(caughtProcess)")
        capture(app, "export-page-success-full-screen")
        done.tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 10), "完成 did not dismiss the export page")
        // The gallery is still in selection mode, so its header shows 取消
        // rather than the add-photo button; the exported photos must remain.
        wait(app.buttons["取消"])
        XCTAssertTrue(firstCell.exists, "Dismissing the export page lost the selected library rows")

        // The original-file path publishes the same page with its own result.
        app.buttons["取消"].tap()
        _ = try waitDeletionState(app, "export-page-selection-ended") { !$0.isSelecting }
        let second = try XCTUnwrap(initial.records.dropFirst().first)
        let secondCell = app.buttons["library-photo-" + second.id]
        wait(secondCell)
        secondCell.press(forDuration: 1)
        let original = app.buttons["library-export-original"]
        wait(original); original.tap()
        wait(pageTitle, timeout: 15)
        let originalSuccess = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "原片导出成功"), object: pageTitle)
        XCTAssertEqual(XCTWaiter.wait(for: [originalSuccess], timeout: 60), .completed,
                       "Original export did not present its success page")
        let originalStatus = app.staticTexts["export-page-status"]
        wait(originalStatus)
        XCTAssertTrue(originalStatus.label.contains("已导出 1 个原片"),
                      "Original export page lost its copied-file result: \(originalStatus.label)")
        capture(app, "export-page-original-success")
        app.buttons["export-page-done"].tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: 10),
                      "完成 did not dismiss the original export page")
    }

    private struct TypographyPolicySnapshot: Codable {
        let dynamicType: String
        let sceneCategory: String
        let windowCategory: String
        let rootControllerCategory: String
        let screenCategory: String
    }

    @MainActor
    private func typographyPolicy(_ app: XCUIApplication) throws -> TypographyPolicySnapshot {
        let probe = app.descendants(matching: .any).matching(identifier: "typography-policy-state").firstMatch
        let value = try XCTUnwrap(probe.value as? String, "Standard typography policy probe is missing")
        return try JSONDecoder().decode(TypographyPolicySnapshot.self, from: Data(value.utf8))
    }

    @MainActor
    private func waitStandardTypography(_ app: XCUIApplication) throws -> TypographyPolicySnapshot {
        let probe = app.descendants(matching: .any).matching(identifier: "typography-policy-state").firstMatch
        wait(probe)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.typographyPolicy(app) else { return false }
            let category = UIContentSizeCategory.large.rawValue
            return state.dynamicType == "large" && state.sceneCategory == category &&
                state.windowCategory == category && state.rootControllerCategory == category
        }, object: nil)
        let readiness = XCTWaiter.wait(for: [ready], timeout: 10)
        if readiness != .completed { print("FILMSIM_TYPOGRAPHY_POLICY_FAILURE \(String(describing: probe.value))") }
        XCTAssertEqual(readiness, .completed,
                       "SwiftUI, scene, window and root controller must all retain the standard size")
        let state = try typographyPolicy(app)
        XCTAssertEqual(state.dynamicType, "large")
        for category in [state.sceneCategory, state.windowCategory, state.rootControllerCategory] {
            XCTAssertEqual(category, UIContentSizeCategory.large.rawValue)
        }
        XCTAssertFalse(state.screenCategory.isEmpty, "The independent system-size input must be observable")
        return state
    }

    @MainActor
    private func logTypography(_ app: XCUIApplication, stage: String,
                               policy: TypographyPolicySnapshot,
                               elements: [(String, XCUIElement)]) throws {
        var measurements: [String: Any] = [:]
        for (name, element) in elements {
            wait(element)
            XCTAssertGreaterThan(element.frame.width, 0, name + " has no visible text/control width")
            XCTAssertGreaterThan(element.frame.height, 0, name + " has no visible text/control height")
            measurements[name] = ["label": element.label,
                                  "frame": [element.frame.minX, element.frame.minY, element.frame.width, element.frame.height],
                                  "hittable": element.isHittable]
        }
        let policyData = try JSONEncoder().encode(policy)
        let value: [String: Any] = ["stage": stage,
            "screen": [app.frame.width, app.frame.height],
            "policy": try JSONSerialization.jsonObject(with: policyData),
            "elements": measurements]
        let json = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        print("FILMSIM_TYPOGRAPHY " + String(decoding: json, as: UTF8.self))
    }

    @MainActor
    func testStandardTypographyEditorFilmLibraryAndExportSheets() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor(previewToolsRegression: true, standardTextRegression: true)
        _ = try waitForLifecyclePreview(app)
        // This pre-probe assertion is a real semantic-font negative control:
        // the old app's .caption2 follows the largest accessibility category.
        let caption = app.staticTexts["当前胶卷"]
        wait(caption)
        print("FILMSIM_TYPOGRAPHY_CAPTION before-policy height=\(caption.frame.height) frame=\(caption.frame)")
        XCTAssertGreaterThan(caption.frame.height, 0)
        XCTAssertLessThan(caption.frame.height, 22,
                          "Current-film caption grew with the system accessibility font instead of staying at its standard size")
        let initial = try waitStandardTypography(app)
        let selected = app.staticTexts["film-selected-stock"]
        wait(selected)
        try logTypography(app, stage: "editor-inline", policy: initial,
                          elements: [("selected-film-semantic-subheadline", selected),
                                     ("current-film-semantic-caption2", caption),
                                     ("development-tab", app.buttons["显影前"]),
                                     ("open-film-library", app.buttons["film-library-open"])])
        capture(app, "standard-typography-editor-inline")

        app.buttons["film-library-open"].tap()
        let count = app.staticTexts["film-library-result-count"]
        expectLabel(count, "25 款胶卷")
        let title = app.navigationBars["胶卷库"].staticTexts.matching(identifier: "胶卷库").firstMatch
        let card = app.buttons["film-library-kodak_portra_400"]
        wait(card)
        XCTAssertLessThan(card.frame.width, app.frame.width * 0.7,
                          "System accessibility size changed the fixed-standard film library into a single-column layout")
        try logTypography(app, stage: "film-library-sheet", policy: initial,
                          elements: [("navigation-title", title), ("semantic-caption-count", count),
                                     ("film-card", card), ("close", app.buttons["film-library-close"])])
        capture(app, "standard-typography-film-library-sheet")
        app.buttons["film-library-close"].tap()
        XCTAssertTrue(app.buttons["film-library-close"].waitForNonExistence(timeout: 10))
        _ = try waitStandardTypography(app)

        _ = openExport(app)
        let exportTitle = app.staticTexts["导出照片"]
        let sizePicker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "图像尺寸")).firstMatch
        try logTypography(app, stage: "export-sheet", policy: initial,
                          elements: [("title", exportTitle), ("jpeg-format", app.buttons["JPEG"]),
                                     ("size-picker", sizePicker), ("cancel", app.buttons["取消"])])
        capture(app, "standard-typography-export-sheet")
        app.buttons["取消"].tap()
        _ = try waitStandardTypography(app)
        XCTAssertTrue(app.buttons["导出当前照片"].isHittable)
    }

    @MainActor
    func testStandardTypographyLibraryNativeAlerts() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let name = "FilmSimLibraryDeletionExperiment-" + UUID().uuidString
        let app = XCUIApplication(bundleIdentifier: bundleIdentifier)
        app.launchArguments = ["--filmsim-library-deletion-experiment", name, "--standard-text-regression"]
        configureMetalValidation(app)
        app.launch()
        wait(app.staticTexts["library-deletion-experiment-ready"])
        let initial = try waitDeletionState(app, "standard-typography-private-library-ready") {
            $0.ready && !$0.busy && $0.liveIDs.count == 3
        }
        let policy = try waitStandardTypography(app)
        try logTypography(app, stage: "library-root", policy: policy,
                          elements: [("app-title", app.staticTexts.matching(identifier: "FilmSim").firstMatch)])

        app.buttons["library-deletion-experiment-error"].tap()
        let error = app.alerts.firstMatch
        wait(error)
        let dismiss = error.buttons.matching(NSPredicate(format: "label == %@", "知道了")).firstMatch
        XCTAssertTrue(dismiss.isHittable)
        try logTypography(app, stage: "native-error-alert", policy: policy,
                          elements: [("alert", error), ("title", error.staticTexts["操作未完成"]),
                                     ("body", error.staticTexts["隔离照片库错误提示回归"]), ("dismiss", dismiss)])
        capture(app, "standard-typography-native-error-alert")
        dismiss.tap()
        _ = try waitDeletionState(app, "standard-typography-error-dismissed") { !$0.busy && $0.error == nil }
        _ = try waitStandardTypography(app)

        let first = try XCTUnwrap(initial.records.first)
        app.buttons["library-photo-" + first.id].press(forDuration: 1)
        let remove = app.buttons["library-delete-photo"]
        wait(remove)
        try logTypography(app, stage: "native-context-menu", policy: policy,
                          elements: [("delete-action", remove)])
        remove.tap()
        let alert = deletionAlert(app)
        let cancel = try XCTUnwrap(usableDeletionCancel(alert))
        let confirm = alert.buttons.matching(identifier: "library-delete-confirm").firstMatch
        try logTypography(app, stage: "native-delete-alert", policy: policy,
                          elements: [("alert", alert), ("title", alert.staticTexts["删除 1 张照片？"]),
                                     ("message", alert.staticTexts["仅删除 FilmSim 内的照片副本和编辑记录。"]),
                                     ("cancel", cancel), ("confirm", confirm)])
        capture(app, "standard-typography-native-delete-alert")
        cancel.tap()
        _ = try waitStandardTypography(app)
        _ = try auditDeletionState(app, expectedIDs: initial.liveIDs,
                                   "standard-typography-alert-cancel-preserves-private-library")
    }

    @MainActor
    func testStandardTypographyChangesWhileOpen() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor(previewToolsRegression: true, standardTextRegression: true)
        _ = try waitForLifecyclePreview(app)
        let before = try waitStandardTypography(app)
        let selected = app.staticTexts["film-selected-stock"]
        let open = app.buttons["film-library-open"]
        wait(selected); wait(open)
        let selectedFrame = selected.frame, openFrame = open.frame
        try logTypography(app, stage: "hot-before", policy: before,
                          elements: [("selected-film-semantic-subheadline", selected), ("open-film-library", open)])
        capture(app, "standard-typography-before-live-system-change")
        // The host changes only this isolated Simulator's system text size
        // after observing this flushed marker. The app stays running.
        FileHandle.standardOutput.write(Data(("FILMSIM_TYPOGRAPHY_HOT_READY " + before.screenCategory + "\n").utf8))
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let state = try? self.typographyPolicy(app) else { return false }
            return state.screenCategory != before.screenCategory
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 45), .completed,
                       "Host must change the isolated Simulator's system text size without relaunching FilmSim")
        let after = try waitStandardTypography(app)
        XCTAssertNotEqual(after.screenCategory, before.screenCategory, "The independent system input did not change")
        XCTAssertEqual(app.state, .runningForeground)
        for (element, frame) in [(selected, selectedFrame), (open, openFrame)] {
            XCTAssertEqual(element.frame.minX, frame.minX, accuracy: 0.5)
            XCTAssertEqual(element.frame.minY, frame.minY, accuracy: 0.5)
            XCTAssertEqual(element.frame.width, frame.width, accuracy: 0.5)
            XCTAssertEqual(element.frame.height, frame.height, accuracy: 0.5,
                           "A live system text-size change resized an app semantic font")
        }
        try logTypography(app, stage: "hot-after", policy: after,
                          elements: [("selected-film-semantic-subheadline", selected), ("open-film-library", open)])
        capture(app, "standard-typography-after-live-system-change")
    }


    /// Entering 画框 must show the compact editor, not an automatic modal.
    /// The summary's 全部画框 entry opens the library explicitly; selecting a
    /// preset applies it and returns to the same summary.
    @MainActor
    func testFrameEditorShowsSummaryAndOpensFrameLibrary() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor()
        let development = app.buttons["显影前"]
        wait(development)
        let finishing = app.buttons["显影后"]
        wait(finishing)
        finishing.tap()
        let cropFrame = app.buttons["裁剪与画框"]
        wait(cropFrame, timeout: 30)
        cropFrame.tap()
        let framePage = app.buttons["画框"]
        wait(framePage)
        framePage.tap()

        let summary = app.buttons["frame-summary-open"]
        wait(summary, timeout: 15)
        let classic = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "经典黑框"),
            object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [classic], timeout: 10), .completed,
                       "First entering 画框 must select the classic frame")
        XCTAssertFalse(app.switches["frame-enabled-toggle"].exists,
                       "The frame enable switch must be removed")
        XCTAssertFalse(app.buttons["frame-compare-bypass"].exists,
                       "The hold-to-preview-without-frame control must be removed")
        let apply = app.buttons["frame-library-apply"]
        XCTAssertFalse(apply.waitForExistence(timeout: 1.2),
                       "Entering 画框 must not open the frame library automatically")
        capture(app, "frame-editor-summary-first")

        app.buttons["frame-library-open"].tap()
        wait(apply, timeout: 15)
        capture(app, "frame-library-full-detail")
        let sealFrame = app.buttons["frame-library-vermilionSeal"]
        wait(sealFrame)
        sealFrame.tap()
        wait(apply)
        capture(app, "frame-library-full-detail-08")
        XCTAssertTrue(apply.isEnabled, "A newly focused frame must be applicable")
        apply.tap()

        wait(summary, timeout: 15)
        XCTAssertTrue(summary.exists, "Applying a frame must return to the editor summary")
        capture(app, "frame-editor-summary-after-apply")
    }


    /// The text signature offers one system face and a weight choice only;
    /// the old 宋体/无衬线/斜体 choices and the oversized size range are gone.
    @MainActor
    func testFrameSignatureUsesSystemFaceAndWeight() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor()
        wait(app.buttons["显影前"])
        app.buttons["显影后"].tap()
        let cropFrame = app.buttons["裁剪与画框"]
        wait(cropFrame, timeout: 30)
        cropFrame.tap()
        app.buttons["画框"].tap()
        wait(app.buttons["frame-summary-open"], timeout: 15)
        app.buttons["frame-library-open"].tap()

        let apply = app.buttons["frame-library-apply"]
        wait(apply, timeout: 15)
        app.buttons["frame-library-vermilionSeal"].tap()
        wait(apply)
        apply.tap()

        let signatureKind = app.descendants(matching: .any).matching(identifier: "frame-signature-kind").firstMatch
        let toolScroll = app.scrollViews.firstMatch
        var attempts = 0
        while !signatureKind.isHittable && attempts < 12 {
            if toolScroll.exists { toolScroll.swipeUp() } else { app.swipeUp() }
            attempts += 1
        }
        wait(signatureKind, timeout: 10)
        if !signatureKind.isHittable { capture(app, "frame-signature-scroll-failure") }
        XCTAssertTrue(signatureKind.isHittable, "Could not scroll to the signature section")
        let textKind = app.buttons["文字"].firstMatch
        wait(textKind, timeout: 10)
        textKind.tap()

        let system = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "系统字体")).firstMatch
        wait(system, timeout: 10)
        XCTAssertFalse(app.buttons["宋体"].exists, "宋体 signature choice must be removed")
        XCTAssertFalse(app.buttons["无衬线"].exists, "无衬线 signature choice must be removed")
        XCTAssertFalse(app.buttons["斜体"].exists, "斜体 signature choice must be removed")
        let semibold = app.buttons["半粗"]
        wait(semibold, timeout: 10)
        XCTAssertTrue(semibold.exists, "Weight choices must be available")
        capture(app, "frame-signature-system-face-and-weight")
    }


    /// The inline text-signature field must offer an explicit way to lower
    /// the software keyboard instead of trapping the user in the editor.
    @MainActor
    func testFrameSignatureKeyboardCanBeDismissed() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor()
        wait(app.buttons["显影前"])
        app.buttons["显影后"].tap()
        let cropFrame = app.buttons["裁剪与画框"]
        wait(cropFrame, timeout: 30)
        cropFrame.tap()
        app.buttons["画框"].tap()
        let summary = app.buttons["frame-summary-open"]
        wait(summary, timeout: 15)
        app.buttons["frame-library-open"].tap()
        let apply = app.buttons["frame-library-apply"]
        wait(apply, timeout: 15)
        app.buttons["frame-library-vermilionSeal"].tap()
        wait(apply)
        apply.tap()
        wait(summary, timeout: 15)

        let signatureKind = app.descendants(matching: .any)
            .matching(identifier: "frame-signature-kind").firstMatch
        let toolScroll = app.scrollViews.firstMatch
        var attempts = 0
        while !signatureKind.isHittable && attempts < 12 {
            if toolScroll.exists { toolScroll.swipeUp() } else { app.swipeUp() }
            attempts += 1
        }
        wait(signatureKind, timeout: 10)
        XCTAssertTrue(signatureKind.isHittable, "Could not scroll to the signature section")
        app.buttons["文字"].firstMatch.tap()

        let field = app.textFields["文字签名内容"]
        wait(field, timeout: 10)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "Typing a signature did not raise the keyboard")
        let dismiss = app.buttons["frame-signature-keyboard-dismiss"]
        wait(dismiss, timeout: 5)
        dismiss.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "The signature keyboard did not lower")
        capture(app, "frame-signature-keyboard-dismissed")
    }


    /// 「全部画框」 must offer an explicit 无 option that removes the mount and
    /// leaves disabled settings behind so a later visit does not re-add 经典黑框.
    @MainActor
    func testFrameLibraryNoneRemovesMount() throws {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = editor()
        wait(app.buttons["显影前"])
        app.buttons["显影后"].tap()
        let cropFrame = app.buttons["裁剪与画框"]
        wait(cropFrame, timeout: 30)
        cropFrame.tap()
        app.buttons["画框"].tap()
        let summary = app.buttons["frame-summary-open"]
        wait(summary, timeout: 15)
        app.buttons["frame-library-open"].tap()

        let apply = app.buttons["frame-library-apply"]
        wait(apply, timeout: 15)
        let none = app.buttons["frame-library-none"]
        wait(none, timeout: 10)
        none.tap()
        wait(apply)
        XCTAssertEqual(apply.label, "不添加画框")
        apply.tap()

        wait(summary, timeout: 15)
        let noneSummary = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", "无画框"),
            object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [noneSummary], timeout: 10), .completed,
                       "Choosing 无 did not produce the no-frame summary")
        capture(app, "frame-library-none-summary")

        app.buttons["frame-library-open"].tap()
        let reopenApply = app.buttons["frame-library-apply"]
        wait(reopenApply, timeout: 15)
        XCTAssertTrue(app.buttons["frame-library-none"].exists)
        XCTAssertEqual(reopenApply.label, "当前：无画框")
    }




}
#endif
