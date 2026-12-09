# Native iOS build

From the project root:

```sh
python3 Tools/gen-project.py
open FilmSim.xcodeproj
```

The `FilmSim` project builds the same
native app and engine for iPhone and iPad with iOS 17 or later. The Swift
module remains `FilmSim`. The `FilmSim` entry keeps its original target ID,
bundle identifier `com.liyang.FilmSim` and development team. Its Xcode 27 JSON
starter is preserved verbatim at `Tools/Legacy/FilmSim-starter.xcproj`; it is
no longer active because it lacked the engine, resource phase and C bridge.

Regenerate after adding or deleting app sources. The generator includes Swift,
Objective-C++, C/C++ and app Metal files under `FilmSim`, excludes the old
`Persistence.swift` starter, and compiles the native C++20 engine into the app.
Object IDs depend only on relative paths. `python3 Tools/gen-project.py --check`
checks whether both generated projects and shared schemes are current.
Generation writes only changed files, preserving timestamps on unchanged
projects, schemes and workspaces to avoid unnecessary Xcode reload prompts.

`FilmSimApp` fixes every root branch to `.dynamicTypeSize(.large)`. Its UIKit
anchor also explicitly pins each app scene's preferred content-size category
to `.large`, including when the original system setting is already Large;
later system changes cannot remove that override. This preserves the existing
font hierarchy instead of forcing every label to the same point size. The
invisible `--standard-text-regression` DEBUG probe records effective SwiftUI,
scene/window/controller categories and the independent screen category.
UIKit categories are read when queried, rather than cached immediately after
installing an override before descendant traits have propagated.
The typography UI cases cover actual semantic labels, film-library/export
sheets, native menu/error/delete alerts (cancel only), and a live system-size
change without restarting the app. Change `simctl ui <isolated-UDID> content_size`
only on a dedicated Simulator; compare measurements at `extra-small`, `large`
and `accessibility-extra-extra-extra-large`. The hot case flushes
`FILMSIM_TYPOGRAPHY_HOT_READY` before waiting for the host to change that size.

The film selector uses the shared, outlined SVG canister artwork from
`Design/film-icons/svg/`. Each filming preset has one original-color vector
image set in `FilmSim/Assets.xcassets`, named `film_<preset-id>`. After updating
the shared artwork, run `python3 Tools/sync-film-icons.py`; use
`python3 Tools/sync-film-icons.py --check` to verify exact catalog coverage and
byte-for-byte artwork/configuration consistency without writing. The sync is
standard-library-only, leaves unchanged files untouched, and reports unexpected
`film_*` assets instead of deleting them. `Assets.xcassets` is already included
by both generated targets; adding these images does not require project changes.

`python3 Tools/check-film-catalog.py` runs the Foundation-only
category/search/guide gate against the real catalog and shared artwork
manifest. Categories use the catalog's monochrome, type and use fields,
including unknown future motion stocks, rather than an ID list. The guide gate
requires exactly one `MobileFilmIntroduction` for every filming stock, so the
split "全部胶卷" library can never open an empty right pane. The normal Session
path keeps selection and paper pairing undoable. The targeted Simulator UI
methods are `testFilmLibrarySearchSelectAndUndo`,
`testFilmCategoriesInlineAndLibrary` and
`testFilmLibraryBlackAndWhiteGuideAndApply` in `EditorGestureUITests.swift`;
run them with the existing editor fixture runner's `--only` arguments. They
assert the new flow: tapping a row shows its guide and the edit changes only
after `film-library-apply`. The keyboard-free black-and-white case also runs
against the iPad form sheet. The list loads the SVG-backed `film_<id>` asset
directly; it does not rasterize artwork through a WebView.

Both targets use `APP icon.icon` as their primary app icon. The original
Icon Composer document is compiled as a resource; edit it in place to update
the icon. The generator keeps the app icon build setting aligned with its name.

## Launch screen, settings links and the WeChat QR

`FilmSim/Views/MobileSplashView.swift` is the cold-launch curtain: a night
darkroom, gold safelight, 135 perforations, the Snell Roundhand wordmark and
the website's `把照片，冲成胶片` slogan, set in its bundled Noto Serif SC
Medium face. `ContentView` holds it for the requested
two seconds and cross-fades to the library. A normal Debug launch shows it;
XCTest launches skip it automatically so the first tap reaches the library.
`--filmsim-skip-splash` (or `FILMSIM_SKIP_SPLASH=1`) also skips it and
`--filmsim-show-splash` forces it for screenshots. The static
`UILaunchScreen` uses the `LaunchBackground` colour (the same `#0d0d0c`) so
there is no white flash before the first SwiftUI frame.

The settings sheet's `支持与关于` rows use the shared constants in
`FilmSim/Model/MobileSupport.swift`: the canonical privacy page
`https://filmsim.pages.dev/privacy`, the homepage `https://filmsim.pages.dev`,
and `filmsim@outlook.com`. The contact sheet's QR is new artwork, generated
by `Tools/build-wechat-qr.py` into `FilmSim/Assets.xcassets/WeChatQR.imageset`
(41 × 41 modules, error correction H, four-module quiet zone, seal-red finder
eyes, app-icon centre). The generator embeds the raw CoreImage matrix; the
script's payload comment records the decoded WeChat add-friend URL. Regenerate
the imageset after changing that URL, then verify the code with a scanner:
Vision decoded the 245/490/735 px assets and their 150–735 px resamples during
the 2026-12-07 check. `testCaptureContact` in
`Tools/site-capture/SiteCaptureTests.swift` drives the production sheet and
saves the contact-card screenshot; `testSplashDoesNotCoverNormalLaunch` guards
the first-tap behaviour.

Cloudflare Pages serves `/privacy` and `/manual` from the `.html` files; do not
add explicit `/privacy /privacy.html 200` rules to `_redirects`, because Pages'
own extensionless redirect loops with them. The canonical privacy URL is used
by the app and by `FilmSim-Website-Pages/_redirects` after the 2026-12-07 fix.

`python3 Tools/check-swift.py` typechecks all production Swift files against
the iOS Simulator SDK without compiling Metal or signing. This is a source
check; it does not prove that the app links, launches or draws its canvas.

`python3 Tools/check-exposure-policy.py` gates the product's one exposure
policy without XCTest: it compiles the real model files and checks that every
develop states the calibrated pre-film exposure for its source kind, that the
engine is never asked to meter, that a library record written before the
policy still decodes, and that film exposure compensation round-trips. The
engine side was verified separately: `film_exposure_ev +1` renders byte for
byte as the same input pre-scaled by two, and its default 0.0 leaves every
pre-change render unchanged.

`Tools/check-editor-ui.py --metal-validation` enables Metal API validation in
the editor and thumbnail experiment launches. Run the thumbnail/canvas and
histogram cases on a booted simulator with fresh isolated fixture directories.
This reproduces unsupported GPU dispatch assertions that an ordinary launch
can miss. Engine, output bands and histogram now use uniform threadgroups;
their padded threads retain the shaders' existing bounds checks. The engine's
64-thread startup math probe remains exact-sized and its fast-math rejection
is still required.

`--only testEditorStageSwitchKeepsPhotoFrameAndZoom` runs on a compact portrait
iPhone. After real zoom and pan gestures it switches stages four times and
compares the actual Metal view frame, coordinator, zoom, pan and development
counts. It also checks selected stage accessibility and reselecting the current
stage without resetting its tool.

`--only testFilmExposureHelpKeepsEditAndPreview` opens and closes the circled
question-mark explanation beside film exposure compensation. It checks the EV,
paper-compensation and post-exposure copy, unchanged exposure and viewport,
no additional development, and no undo-history entry.

`--only testFilmEdgePanelShowsFramingCardAndVisibleGroups` runs the edge
experiment on the film-edge fixture. Adding `--film-edge` to the editor
experiment now opens the development stage directly on the edge panel. The
gate requires the full-width 裁切与旋转 card directly below the master switch,
checks the disabled state explains what the feature adds, opens the card, flips
the real gate framing and checks the card reports 已调整, then scrolls through
the visible chip rows and the light and seed groups. The red
control fails the old inline text link for being text-sized; the record and
screenshots are in
[2026-12-06-film-edge-panel.json](../Validation/2026-12-06-film-edge-panel.json).

`--only testExportProgressAndSuccessUseFullScreenPageWithReservedFooter` drives
the real isolated library-deletion experiment through the export sheet. Grant
Simulator Photos add permission first with
`xcrun simctl privacy <udid> grant photos-add com.liyang.FilmSim`. It asserts a
full-window export page, the exact success text, a reserved empty band below the
完成 button, dismissal back to the selected library, and the original-file
export page.

`--only testDuoEditorSplitFollowsPhysicalFold` requires a fully open Duo. It
reads raw system division frames (including inactive regions) independently
of the pane calculation and compares their global edges with the actual Metal
view and stage picker, then verifies real photo zoom without development.
Set the pose in Device Hub first: this simulator's displayed pose does not
reliably follow XCTest orientation requests. Use Device Hub for fold/rotation
transitions and confirm the raw region, retained coordinator/zoom, and unchanged
development counts. Reserved-region frames already include avoidance margins;
an inactive fold can therefore report a nonzero frame width.

`--only testDuoExpandedEditorUsesWindowAxesAndFold` checks the runtime hinge
policy, both declared landscape directions and actual canvas/tool boundaries
against the system fold in the current wide or tall inner-display pose. Set
that pose in Device Hub; physical direction enums are not an inner-display
layout contract. The compact-phone fullscreen regression also asserts that
the OS window and orientation mask remain portrait after the project declares
landscape support.
The closed Duo display also ignores `XCUIDevice` orientation requests on the
tested iOS 27.2 runtime: XCTest reports a change while the app's physical
orientation remains portrait. Use Device Hub to select the display/pose.
`Validation/2026-11-10-duo-orientation.json` records the earlier compact
fullscreen behavior; Duo now keeps its native editing bars instead.

`--only testDuoSystemEditorBarsFollowSystemEdge` first requires actual native
navigation/toolbar descendants for Back and Export, before reading the new
`system-toolbar-state` probe. It independently checks button geometry against
the system's vertical edge or horizontal row, opens and cancels export options,
and verifies retained canvas/texture/render counts. An old custom-header build
must fail for lacking native bar descendants.

`--only testDuoSystemLibraryActions` uses the isolated deletion-regression
library. It checks native Add Photos, Camera and Settings against the current
system edge, then opens import options, camera and settings. It also checks the
72-point shutter, custom selection controls, and gallery integrity. Use
`--duo-expected-edge trailing` for a right-hand bar and
`--duo-expected-edge horizontal` for the tall inner display. On an ordinary
iPhone, `--only testPhoneLibraryActionsStayInCustomHeader` checks the same three
actions in the custom header and logs their frames.
`testDuoCameraKeepsErgonomicLayout` protects the original camera composition on
Duo. Its first check rejects a relocated 44-point toolbar shutter, then checks
the 72-point control and custom camera actions. A wide camera window uses native
axes: the shutter stays in the right column, with mode above and zoom below.
An expanded portrait window keeps the capture row at the bottom. HUD and review
content follow those native axes without another physical rotation. Ordinary
iPhones retain their gravity-driven layout inside a portrait system window;
Duo's outer display now uses native window axes too, so it rotates with the
whole app instead of only its camera chrome. The library's camera entry remains
in its system toolbar; its background bars may remain in the accessibility tree while
the custom camera is presented.

`testDuoExpandedCameraUsesWindowLayout` requires the reported camera layout to
match the actual camera canvas aspect, then checks raw control coordinates.
It compares shutter alignment with the full-window live preview frame because
the accessibility canvas frame can be a union of child controls, rather than
the viewport bounds. The former centered photo rectangle remains a reference
for controls/HUD and post-capture review, not the live preview's visible extent.
From the project root, run the installed Debug app with an isolated fixture:

```sh
python3 Tools/check-editor-ui.py --udid <Duo-UDID> \
  --fixture-name FilmSimExportExperiment-duo-camera-native-axes \
  --fixture /absolute/path/to/test-image.png \
  --only testDuoExpandedCameraUsesWindowLayout \
  --duo-expected-camera-layout landscape \
  --output /tmp/filmsim-duo-camera-landscape
```

Run it again with `--duo-expected-camera-layout portrait` and a fresh output
directory for the other pose. This option forwards
`FILMSIM_DUO_EXPECTED_CAMERA_LAYOUT=portrait|landscape` and waits up to 60 seconds
for the actual camera canvas aspect; select the expanded pose in Device Hub
after launch. The old wide-window/bottom-shutter implementation must fail the
window-axis assertion. See the [native camera axes record](../Validation/2026-11-11-duo-camera-native-axes.json)
for measured coordinates and results, and the earlier
[control restoration record](../Validation/2026-11-11-camera-layout-restored.json).

The normal library's full-screen camera owns a visible hinge observer in its
presented hierarchy, independently of the covered library presenter. Hinge
availability changes and scene activation invalidate supported orientations
and request `.iOS()` geometry with no preferred direction, so any Duo display
may rotate to either orientation. Ordinary iPhones retain the portrait policy
and their existing internal gravity layout.

Lifecycle acceptance must also use the normal library/camera entry, without
an experiment controller: leave the camera open through Close/Open, both native
rotations and Home/foreground transitions. `testDuoProductionCameraUsesExpandedWindow`
opens that normal production camera, checks the expanded geometry and leaves it
open for the live sequence; it does not capture or modify any photo. The DEBUG launch flag
`--filmsim-orientation-regression` exposes `camera-orientation-policy` on that
normal path. Its scene mask, expansion, activation, effective orientation,
orientation lock and actual window bounds complement the control geometry;
the opted-in UI gates print the raw value as `FILMSIM_DUO_CAMERA_SCENE`.
Inspect text upright in the active Device Hub host view as well as display
pixels. An automatically oriented PNG alone cannot establish the host's visual
orientation. See the [camera fold/lifecycle record](../Validation/2026-11-11-duo-camera-fold-lifecycle.json)
for the observations and results.
The opposite-landscape Close/Open path is **not a full lifecycle pass** on the
tested Device Hub/iOS 27.2 environment: the entire host view can return rotated
180 degrees even with expanded state, mask 26 and an active unlocked scene.
With FilmSim backgrounded, Apple's Settings app independently reproduced the
same fold handover failure. This establishes a display/runtime limitation
outside FilmSim; it does not invalidate the separate native-coordinate,
72-point-control and ordinary-iPhone gates, or establish that FilmSim fixed
the host display orientation. On an expanded tall window the effective scene
orientation can be portrait or portrait-upside-down (1 or 2); a closed portrait
window must retain the ordinary portrait value 1.

`testDuoSystemBackReturnsToLibrary` opens a real isolated-library photo, uses
the native Back item, and checks both the returned library and its disk audit.
Pass `--duo-expected-edge horizontal` for portrait-inner acceptance, or
`--duo-expected-edge trailing` for the outer display, to wait on the actual bar
edge after launch. Directory names and the pre-launch Device Hub pose are not
proof of the tested pose. Inner-display `app.screenshot()` may capture a black
inactive display; a `simctl io screenshot --display=3` capture supplies active
display pixels, but must be paired with the visible Device Hub orientation
check above. See `Validation/2026-11-10-duo-system-bars.json`.

The native containers follow Apple's
[vertical-bar guidance](https://developer.apple.com/videos/play/tech-talks/111462/)
and [Duo design guidance](https://developer.apple.com/design/human-interface-guidelines/designing-for-iphone-duo).
Hinge availability includes the closed display; `toolbarVerticalEdge` is read
inside each `NavigationStack`. No custom right-hand rail or model-name check
chooses bar placement.

An unsigned simulator build is:

```sh
xcodebuild -project FilmSim.xcodeproj -scheme FilmSim \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/FilmSimDerived CODE_SIGNING_ALLOWED=NO build
```

The Xcode installation needs its official Metal Toolchain component. The build
reports a missing component and stops if the selected toolchain cannot compile
Metal; these scripts never install tools. Device signing uses the retained team
for `FilmSim`.

The resource phase compiles all engine shaders separately for the selected
iOS SDK with `-fmetal-math-mode=safe` and
`-fmetal-math-fp32-functions=precise`. Engine startup independently checks that
math mode. App shaders use Xcode's normal `default.metallib`; the engine loads
`SpektraResources/engine/spektrafilm.metallib`. A macOS engine library is never copied.
The resource phase removes the previous output library before checking the
toolchain, so a failed build cannot keep a stale engine library.

The app bundle contains:

```text
SpektraResources/
  engine/                  # tracked constants/profiles, product profiles, iOS metallib
  StockCatalog.json
  Licenses/
```

Inputs are read from the repository's tracked licence texts. No missing
canonical licence file is restored. Use
`Tools/prepare-resources.sh --check-inputs` to verify the data inputs without
compiling Metal or creating an app bundle. The app target has no test host or
XCTest target yet; CPU export tests can run with their standalone harness.

The resource phase also calls `build-jpeg.sh`, which compiles the pinned
libjpeg-turbo 3.2.1 source for the selected SDK and architectures. It produces
`$(DERIVED_FILE_DIR)/FilmSimJPEG/libjpeg.a`, the archive linked by both projects;
no global CMake or assembler installation is needed. ARM64 uses upstream Neon,
and x86_64 simulator builds use its scalar code. The app's JPEG path consumes
scanlines through `FilmSim/Export/FilmSimJPEG.h` and never enters ImageIO.

The bundle carries `libjpeg-turbo-LICENSE.md`, `libjpeg-turbo-README.ijg` and
`libjpeg-turbo-FILMSIM-NOTICE.md` under `SpektraResources/Licenses`. The Settings
licence page credits libjpeg-turbo alongside the other bundled components. `check-app-bundle.py /path/to/FilmSim.app` verifies
the real Foundation bundle identifier, resources and readable licence files;
`--self-test` checks that each JPEG licence is required.

`bash Tools/check-export.sh` runs codec, ICC, metadata, strip-order, cancellation
and no-overwrite regressions. Add `--large` to encode a synthetic 8064×6048 JPEG
and sample its incremental process footprint. That measurement covers the JPEG
codec test, not the complete RAW and physical-render pipeline.

## Duo camera simulation (DEBUG Simulator only)

`--filmsim-duo-camera-simulation` enables FilmSim-local animated test signals
inside the normal camera page. It does not inject a system camera, access the
Mac camera, construct a RAW capture session or create a photo. Ordinary iPhone
and Duo retain their camera control geometry and existing native RAW capture
flow. The
native camera page has no front-photo capture entry yet; this simulation UI does
not establish native front-camera capture support. The existing
72-point shutter and camera controls keep their layout; the shutter remains
disabled in this UI-only mode.

Launch the installed DEBUG simulator app, then open its normal library camera
button:

```sh
xcrun simctl launch --terminate-running-process <Duo-UDID> com.liyang.FilmSim \
  --filmsim-duo-camera-simulation
```

The optional `--filmsim-duo-camera <id>` selects the initial signal. The
existing `camera-lens-picker` button opens the five-source selector, framing
choices and front-preview mirror toggle:

| ID | Signal | Default framing |
| --- | --- | --- |
| `rearMain` | Rear main | 4:3 photo reference |
| `rearUltraWide` | Rear ultra wide | 4:3 photo reference |
| `outerFront` | Outer front | Photo crop follows the logical screen |
| `innerFront` | Inner front | Photo crop follows the logical screen |
| `virtualFront` | Automatic front | Outer when closed, inner when expanded; photo crop follows the logical screen |

For example, start with automatic front selection:

```sh
xcrun simctl launch --terminate-running-process <Duo-UDID> com.liyang.FilmSim \
  --filmsim-duo-camera-simulation --filmsim-duo-camera virtualFront
```

Both front references now default to **照片 4:3**, with automatic crop orientation:
4:3 in a logical landscape camera UI and 3:4 in portrait. The top format slot
becomes `camera-front-crop`; a tap immediately reverses the photo crop orientation
and locks that manual choice. Its long-press menu offers **跟随屏幕方向** to restore
automatic behavior. The lens panel also exposes **跟随屏幕 / 横向 / 竖向** through
`duo-front-crop-automatic`, `duo-front-crop-landscape` and `duo-front-crop-portrait`.
Changing crop orientation selects the center region of the same square source
scene; it does not rotate the whole test card or change the camera chrome.
The square source is available only as the front camera's explicit
**方形测试** diagnostic. Rear cameras still default to the 4:3 photo reference.
The **视频 16:9** option supplies a 16:9/9:16 crop reference; it does not record video.

The live viewfinder covers the entire camera window, including safe areas,
with buttons floating over the picture and no letterbox or pillarbox padding.
Native preview uses `resizeAspectFill`; the generated signal follows the same
uniform-fill rule. The selected photo crop and the visible viewport have
independent proportions: first select the centered photo region from the square
source, then scale it uniformly to fill the viewport and clip any remaining
overflow. This preserves shapes without promising that every edge of the photo
is visible in the preview. **方形测试** identifies a square source, not a complete
1:1 frame on screen; it also fills the viewport. The original shutter and
parameter positions, and the existing post-capture review layout, remain in place.
The additional clipping needed to fill the screen affects live display only:
it is not written into the DNG and does not automatically become an editor crop.
Review continues to fit the frozen preview inside its existing photo rectangle.

Apple documents square front sensors and automatic physical front-camera
switching in its [Duo camera talk](https://developer.apple.com/videos/play/tech-talks/111465/).
Its [Duo specifications](https://www.apple.com/iphone-duo/specs/) identify the rear
main and ultra-wide cameras. The native
[`dynamicAspectRatio`](https://developer.apple.com/documentation/avfoundation/avcapturedevice/dynamicaspectratio)
API starts with the first entry in the active format's supported aspect-ratio
list; following the logical screen is FilmSim's default policy in this UI,
not an automatic behavior supplied by that property. Native adoption would
require checking the active format's supported ratios before selecting 3:4 or
4:3. This UI task does not add native front-camera capture.
Front-camera simulation offers an explicit mirror toggle. The source crop keeps
its selected aspect and includes direction markers, so mirroring and uniform
scaling can be inspected without a webcam image.

The local SDK device profile contains no physical-camera `activeFormat` table.
These references therefore do not certify every real format's dimensions,
sensor readout, field of view or physical installation angle. In particular,
rear 4:3 is a photo reference frame, not a claim about the full sensor.
Native preview/capture orientation remains AVFoundation's responsibility,
including `RotationCoordinator`; the generated signal is only for UI checks.

The updated `testDuoAllSimulatedCameras` gate selects all four physical references
and automatic front, checks animation and the disabled shutter, toggles mirroring,
and checks photo framing by default, plus explicit square and video sources.
`testDuoFrontCropOrientation` checks the default screen-following photo crop,
tap-to-reverse manual choices across both front cameras, restoration through the
lens panel, unchanged control positions, and viewport coverage of the camera
window. Crop proportions are checked as source/crop state; the signal's visible
accessibility frame covers the viewport and is not required to equal the photo
aspect ratio. Select the current expanded pose in Device Hub:

```sh
python3 Tools/check-editor-ui.py --udid <Duo-UDID> \
  --fixture-name FilmSimExportExperiment-duo-camera-simulation \
  --fixture /absolute/path/to/test-image.png \
  --only testDuoFrontCropOrientation \
  --duo-expected-camera-layout landscape \
  --output /tmp/filmsim-duo-camera-simulation-landscape
```

Repeat with `--duo-expected-camera-layout portrait` and a fresh output directory
for the tall inner display. Use `--only testDuoAllSimulatedCameras` for the broader
source, mirror and full-window preview gate. The shared runner requires an isolated
fixture even though these gates use generated signals instead of that image.
The updated `testDuoClosedSimulatedFront` checks automatic selection of the outer
camera, the default 3:4 photo crop and the closed display's native layout; the
closed display now allows both orientations. It waits for Device Hub to select
Closed after launch, because XCTest
may restore an Open pose while starting.
The Device Hub system-display reversal described above remains a separate
limitation and must still be checked in the visible host view.
The [earlier Duo camera simulation record](../Validation/2026-11-11-duo-camera-simulation.json)
retains the historical square-default source/mirror/open-close results.
Current photo defaults, front crop orientation and full-window viewport results are recorded in the
[front crop validation record](../Validation/2026-11-11-duo-front-crop.json).

## RAW camera validation

The gallery header's `library-camera` icon opens `MobileCameraView` directly,
left of the add button. The add sheet contains Photos and Files imports only;
multi-selection starts through a photo's context menu, with Cancel in its header.
AVFoundation runs on its own serial
queue, selects Bayer RAW independently of ProRAW, and uses the same durable
capture/Session handoff for all lenses. Both generated projects link
AVFoundation and carry camera plus Photos-add usage descriptions.

`FilmSimTests/MobileCameraCoreRegression.swift` documents its Foundation-only
compiler command; it checks S-meter convergence against an independent scene
brightness model, bounded steps, hardware ranges, mode ownership, original
save preferences and the camera framing guides. The guide checks cover the
three shared preference keys, malformed values, sparse BGRA histogram sampling
(padded rows, channel identity, Rec.709 luma and invalid buffers) and the
horizon roll/tolerance/window-rotation math. Reversing the meter correction must
fail. The filesystem gate
uses a real DNG and isolated directories, with deliberately broken
implementations required to fail before checking production:

```sh
python3 Tools/check-capture-storage.py /absolute/path/to/real.dng \
  --output /tmp/filmsim-capture-storage.json
python3 Tools/check-capture-attempts.py /absolute/path/to/real.dng \
  --output /tmp/filmsim-capture-attempts.json
```

It covers pre/post-publication failures, original hashes, RAW native dimensions,
bounded thumbnails, deletion of unconfirmed originals at restart, retirement of the
removed rejected-attempt archive, stale snapshots, guarded deletion, unknown Photos
receipts, safe incomplete-intent removal and late RAW callbacks. It never requests
Photos permission or uses the normal photo library.

For real Simulator UI, copy a DNG to
`Documents/FilmSimCaptureExperiment-<UUID>/Fixtures/capture.dng` in the installed
app, then use `Tools/check-editor-ui.py` with a matching fresh
`--fixture-name FilmSimExportExperiment-<UUID>` and `--fixture /path/to/real.dng`.
Select the relevant `--only` methods:

- `testCameraEntryUnsupportedAndSettings`: header icon left of Add, direct full-screen
  entry/close, import-only add sheet, unavailable Simulator camera, all modes,
  original-save toggle and preference relaunch.
- `testCapturedDNGWorkflowPersistsAndOpensEditor`: completed-RAW input through the
  production root handoff, actual Metal preview, edit and original persistence.
- `testCapturedDNGNativePhotosOriginalSave`: **creates a Simulator Photos asset**;
  grant Simulator `photos` and `photos-add` before the run. Test-only readback
  streams the actual original resource and compares SHA-256. Production asks
  only for add access.
- `testCapturedDNGPhotosDeniedStillEdits`: deny Simulator `photos` and
  `photos-add` first; verifies a failed original-save receipt while local editing
  and retry remain available. Restore the prior Simulator authorization after
  the run.

The confirm-page regressions need `--camera-review-fixture /path/to/real.dng`
(optionally `--camera-review-restart-fixture` with a contrasting DNG). The runner
creates the isolated directories itself. `testCameraReviewRetakeThenConfirmUsesProductionEditor`
covers retake and confirm. `testCameraReviewPreviewTracksPhysicalOrientation` ends by
closing the review and asserts the unconfirmed original is deleted.
`testCameraUnconfirmedReviewIsDeletedOnRestart` relaunches the app and asserts the
pending original is gone, the library is unchanged and no `library-capture-recovery`
entry exists.

Use a distinct UUID and fixture directory for each workflow run. The normal
library fingerprint is checked; source bytes and user photos are preserved.
The injected workflow proves capture completion to editing, not camera hardware.

Physical DEBUG builds accept `--filmsim-camera-experiment
FilmSimCameraExperiment-<UUID>`. The screen waits for the user to press Start
before enabling the camera or taking real photographs. It runs each physical
rear lens through AUTO/M/WB/S/A when supported, saving DNGs and
`camera-report.json` only to that isolated Documents directory, with flash off.
It does not write the normal library or Photos. The 2026-11-06 iPhone 18 Pro Max
iOS 27.3 run passed 13 captures; the newly captured Bayer DNG also passed
`check-raw-import.py` pixel decoding and native Simulator PhotoKit readback.
Detailed scope and remaining hardware checks are in the app README and
`Validation/2026-11-06-camera-*.json`.

Add `--filmsim-camera-resolution-check` to that physical diagnostic launch to
test each supported RAW kind/native size and intermediate apertures ƒ/2.13 and
ƒ/3.37. Start remains user-controlled, flash stays off, and originals remain
isolated. The 2026-11-09 run returned true 8064×6048 ProRAW and 4032×3024 RAW/ProRAW
on all three rear lenses, plus matching intermediate-aperture EXIF. Requested
dimensions/raw kind are optional capture metadata, separate from resolved RAW
dimensions; legacy manifests remain readable. `--filmsim-camera-capabilities-check`
instead runs an automatic **read-only** capability scan, with no capture calls.
Native A capability probes bound floating readback drift (e.g. ƒ/4.001393 above
the declared ƒ/4 maximum) before the support query, without rewriting measured
readbacks or snapping arbitrary requested apertures.

The DEBUG Simulator flag `--filmsim-camera-controls-experiment

For manual screenshots of the camera screen, add --filmsim-camera-fixture and put a
portrait RAW preview at Documents/CameraFixture.jpg in the Simulator app
container. The production camera UI then renders that image as its live
viewfinder (no AVCaptureSession, no synthesis in post) and the exposure row uses
the fixture's metadata from MobileCameraController.controlsRegression.

FilmSimCameraControlsExperiment-<UUID>` injects only supported control data,
using an isolated preference suite. It never starts AVFoundation, captures,
creates a Session/library or writes Photos. Its production `MobileCameraView`
exercises actual sliders, menu hits and shutter pixels. `testCameraPortraitLayoutSurvivesPhysicalRotation`,
`testCameraSupportedManualWhiteBalanceLayoutAndWhiteShutter` and
`testCameraContinuousApertureAndExplicitHighResolutionSelection` cover portrait camera
anchors through left/right physical rotation, caption rotation, WB/shutter
nonintersection, continuous f-values and explicit ProRAW 48 MP selection. The
ordinary-root test additionally checks normal gallery rotation after closing
the camera, proving the scene's portrait lease is released.

`--filmsim-camera-level-fixture <degrees>` adds a DEBUG Simulator-only fixed
horizon roll for the level-guide layout gate; it is ignored on device.
`testCameraGuideSwitchesAndOverlays` enables the grid, level and histogram in
camera settings, checks the grid against the live preview rectangle, the
injected level reading and the histogram's preview corner, switches them off,
and verifies that the app settings and camera settings share one record:

```sh
python3 Tools/check-editor-ui.py --udid <UDID> \
  --fixture-name FilmSimExportExperiment-camera-guides-<UUID> \
  --fixture /path/to/test-image.png \
  --only testCameraGuideSwitchesAndOverlays \
  --output /tmp/filmsim-camera-guides
```

The controls experiment never starts AVFoundation, so its histogram shows
“正在计算” and its level uses the injected roll. Real BGRA preview frames,
device motion and RAW/ProRAW capture with the histogram output remain
physical-device checks.

## Full RAW export regression

`check-full-export.py` compiles the actual renderer, decoder, models, codec and
metrics. From the repository root, after an arm64 Simulator build:

```sh
python3 Tools/check-full-export.py \
  --platform simulator --device <booted-simulator-UDID> \
  --derived-data /tmp/FilmSimDerived --output /tmp/filmsim-full-export \
  --repeat 3 /path/to/sample.DNG
```

For macOS Metal validation of the same production chain:

```sh
python3 Tools/check-full-export.py \
  --platform mac --derived-data /tmp/FilmSimMacRegression \
  --output /tmp/filmsim-full-export-mac --quarter-turns 1 \
  /path/to/sample.DNG /path/to/another.ARW
```

Mac mode builds the current C++ sources and macOS JPEG library, uses the tracked
macOS engine resources plus product profiles, and compiles the actual
`MobileOutput.metal` for injection into the renderer. It never substitutes a
macOS metallib in an iOS app. Inputs run sequentially with film edge, fixed
date, grain and spatial effects enabled. The gate verifies JPEG dimensions,
ICC chunks, final EOI and thumbnail decoding without decoding a full output
bitmap. Native `.memory.json` reports separate RAW decode, engine open,
physical rendering/scan and GPU output/encoding; `batch-release.json` measures
explicit idle-resource release. A 20 ms sampled peak can miss shorter spikes;
the OS lifetime peak is reported separately and can include older jobs.

The standalone gate explicitly uses the DEBUG measurement admission seam,
limited to executables without a bundle identifier, so it is not a check of
shipping admission policy. The app cannot skip admission with that flag.
Simulator imports require a
CoreSimulator Documents path; Mac imports require an isolated temporary
`CFFIXED_USER_HOME`. Only copies imported by this run are removed; source
photos are never overwritten or bundled. Device GPU limits can differ from
Simulator/Mac: whole-image mappings still exist and a low `maxBufferLength`
may prevent a large RAW even when the codec is bounded.
In this environment Simulator's `os_proc_available_memory` returns zero, so
only Simulator uses half the host's physical memory for development admission
and disables the live pressure threshold based on that invalid value. This
does not model an iPhone's memory budget; physical-device admission and live
pressure checks retain their original system-memory policy.

The DEBUG app also has a device measurement launch hook:
`--filmsim-export-experiment FilmSimExportExperiment-<unique-name>`. It reads
RAW fixtures only from that isolated Documents subfolder and writes unique
`Results/Run-*` folders with `results.json` and memory reports. It is not the
normal app launch flow and uses the app's normal admission and live pressure
checks. The final iPhone 18 Pro Max nine-file run completed 9/9 with these checks
enabled and no bypass environment variable; see the app README for measurements.

Both generated targets use `FilmSim/FilmSim.entitlements` with Apple's
`com.apple.developer.kernel.extended-virtual-addressing` capability. File-backed
GPU planes still reserve virtual address space; this entitlement does not raise
the physical-memory budget. Automatic signing must use a profile containing the
capability (Xcode can refresh it with `-allowProvisioningUpdates`). There is no
increased-memory-limit entitlement. Verify the signed app, not just the source
plist: `codesign -d --entitlements - /path/to/FilmSim.app`.

On a DEBUG physical device, `--virtual-address-probe` runs a separate sparse
reservation experiment instead of exporting. It maps aliases of one unlinked
sparse file, up to 64 mappings of the reported 787,631,760-byte portrait plane
(rounded to VM pages), without touching the pixels or creating Metal buffers.
`virtual-address.json` records capacity before/after signing, physical footprint,
VA and cleanup. It proves a lower bound on reservations in that process; mapped
bytes are neither RAM use nor an exact measure of remaining address capacity.
All mappings/fds are released before the cleanup snapshot and report write.

For read-only reproduction of a saved photo, `--library-fixture <filename>
--copy-library-edit` copies its current metadata/settings into the diagnostic
session and imports a temporary source copy. It never writes the saved library.
`--warm-preview-count 30 --repeat-export 2` exercises repeated previews and exports
on the same renderer. `--migrate-crop` also exercises false→true edge framing;
without it the existing finished-image geometry is retained as a stress case.
Reports include task virtual size/region counts separately from physical memory.

`bash Tools/check-export-progress.sh` checks phase semantics and the production
codec callbacks with warnings as errors. It verifies actual row counts including
a short tail, indeterminate finalization, cancellation before atomic publication,
and that the Renderer compatibility callback cannot report completion at the
last encoded row. `check-full-export.py` also audits real decode / scan / encode
row events and checks that its sole file-completed event follows publication.

The app shows measured work within the current phase. Physics, opaque codec
finalization, fsync/publication and the Photos transaction show busy state when
no work counter is available. It does not display a weighted estimate of total
elapsed or remaining time. The batch count advances once per successful native
Photos completion, separately from the count of generated export files.

Normal export requests `.addOnly` Photos authorization before creating the
export folder or rendering. The generator supplies `NSPhotoLibraryAddUsageDescription`
and links Photos. `MobilePhotoLibrarySaver` submits the exported file URL using
`PHAssetCreationRequest.addResource(with: .photo, fileURL:options:)` and
`shouldMoveFile = false`; it never loads the full image into `Data` or `UIImage`.
JPEG, HEIF, PNG and TIFF are submitted unchanged; native validation failures
are reported without conversion. Generated files remain available for manual
sharing or retry. Successful export does not open a share sheet automatically.
Cancellation before submission stops the save; cancellation after submission
waits for the native result, records that result and then stops the batch.
A transient PhotoKit failure (`PHPhotosErrorOperationInterrupted`, 3301, or a
network error while committing) is retried on the same file with a short
backoff before it is reported; a failed attempt committed nothing, so the retry
cannot duplicate the asset. Permanent rejections are not retried.

`FilmSimTests/MobilePhotoLibrarySaverRegression.swift` contains the standalone
mock-client gate command. It covers add-only permission outcomes, retained
files, transient 3301 retries with a bounded budget, permanent native errors
that are not retried, and cancellation before/after submission — without
prompting for permission or adding any Photos assets. `ExportBatchProgressRegression.swift`
checks stale stage/run callbacks, monotonic phase progress and confirmed-save
counting without depending on PhotoKit timing.

For an explicit DEBUG Session/Photos integration run, add `--session-export`
to `--filmsim-export-experiment FilmSimExportExperiment-<unique-name>`.
It uses the actual Session/UI and native Photos adapter, and **creates real
Photos assets** after authorization. `--export-format jpeg|heif|png|tiff` selects
the format; `--only-fixture <filename>` restricts the input. Reports are written
to `Results/Session-*/session-results.json`, including saved asset identifiers,
generated files and observed phases. `--expect-photos-denied` asserts that a
denied system permission prevents generation; `--cancel-after-first-save`
checks that a submitted save is counted before cancellation prevents the next.
These launches are separate from the file-only measurement hook above.

On 2026-11-05 the native iOS Simulator Session runs saved JPEG, HEIF, PNG and
TIFF 2/2 each to Photos, with native asset identifiers in every receipt. Denied
permission caused zero renders and zero generated files. The cancellation case
cancelled after the first native Photos commit but before Session bookkeeping:
it finished with one saved asset and one generated file out of two inputs,
`cancelRequested = true`, and the second input never started. Every run reported
`fractionsValid = true`. All 35 production Swift files passed full typechecking
with warnings as errors; Debug Simulator, Debug Device and Release Device SDK
builds passed. See `Validation/2026-11-05-export-progress-photos.json` in the app
directory. Photos saving has not yet been verified on a physical iPhone. The
previous nine-file physical-device run measured file export and memory.

## High-resolution RAW memory

`python3 Tools/check-memory-policy.py --output /tmp/FilmSimMemoryPolicyValidation.json`
compiles the production `MobileMemoryPolicy` and its standalone regression. It
admits a reduced 48 MP RAW decode (1536 px preview, cache package and a 4096 px
export), admits a file-backed full-resolution 48/60 MP export on a 4 GB budget,
and admits a 102 MP full-resolution export only when the process budget is above
its 2.52 GiB plan (measured on iPhone 18 Pro Max). The same 102 MP plan stays
refused on a 4 GB iPhone. A deliberate mutation restores the previous
whole-frame `sourcePixels*48` estimate; that build must fail the 48 MP
full-resolution assertion before the production policy is accepted. The gate
checks arithmetic only: it decodes no pixels and allocates no image.

The DEBUG device hook
`--filmsim-raw-memory-experiment FilmSimRawMemoryExperiment-<unique-name>`
measures the real `CIRAWFilter` path. It redirects `MobileLibrary.folder` to that
named Documents subfolder, imports only its own DNG copy, and sweeps production
decoder limits (512…2048 and full), ImageIO embedded thumbnails, draft mode, the
production renderer preview, the thumbnail package, a 4096 px JPEG export and a
warm repeat. It writes `report.json` beside the fixture and prints `RAWMEM ` JSON
lines so a console capture survives a jetsam; the report records native and
embedded dimensions, decoder version, admission required/available bytes, peak
footprint, minimum available memory, artifacts and failures. Pull the report and
the cache/export files before reinstalling: installation replaces the app
container, and the isolated directory is rebuilt. The hook needs the DNG at
`Documents/IMG_3524.DNG`. Push it with the full destination filename
(`--destination Documents/IMG_3524.DNG`); a bare `--destination Documents`
replaces the container's Documents directory with the file.

Measured on iPhone 12 (iOS 27.2.1) with a 6048x8064 ProRAW: 1536 px decode peak
157–193 MB, full decode 160–210 MB, preview 4.2–4.7 s; the thumbnail package
produced a 288x384 / 39 KB edited JPEG and a 1152x1536 / 345 KB original snapshot
in 2.9 s with no failures. Export uses a 512-row banded slab; measured in
Release: 48 MP ProRAW full 85.2 s / 205 MiB, 4096 px 15.9 s / 162 MiB, 60 MP full
still over one minute. A 102 MP Fujifilm RAF is refused on the 4 GB device.
On an iPhone 18 Pro Max (iOS 27.3, 3.28 GiB process budget) the same 102 MP
export passes admission and completes in 43.4 s at 312 MiB, 11648x8736 /
62.4 MB; 48 MP full 11.0 s / 253 MiB. The normal whole-frame engine path is not
usable (per-process-limit even on the 12 GB device), so the file-backed/banded
path and the 512-row slab are required for both tiers. `python3
Tools/check-export-estimate.py` gates the sheet's duration policy: a full
resolution estimate over 60 s is removed from the picker and defaults to 4096,
with an explicit notice; 18 Pro Max 48/102 MP stay full resolution.
`python3 Tools/check-export-fallback.py` gates the runtime fallback: when the
default one-minute limit is enabled, a full-resolution render is capped at
60 s and a file-backed plane mapping failure or timeout retries the same photo
at 4096, while explicit 4096 selections and user cancellations never retry.
`FilmSim/Model/MobileExportPreferences.swift` stores the Settings toggle that
turns the time cap off (`limitsFullResolutionDuration`); the mapping-failure
retry remains active either way. The production renderer rebuilds the engine
before and after every developed export so file-backed scratch cannot
accumulate across attempts. The 18 Pro Max 100 MP UI export is 44.5 s; a forced
deadline probe produced the 4096 fallback in 3.8 s and the success page named
the fallback. Evidence:
`Validation/2026-12-04-48mp-raw-import-memory.json`,
`Validation/2026-12-04-full-resolution-export-progress.json`,
`Validation/2026-12-04-low-memory-export-throughput.json` and
`Validation/2026-12-04-102mp-export-fallback.json`.

The grain draws are the engine's one full-frame submission that the A14 trace
identified. In export memory mode the three grain kernels are submitted as
contiguous 512-row bands, keyed on the global pixel index, so the picture is
unchanged: with `SPEKTRAFILM_FIXED_SEEDS=1` (a test seam that pins the grain
and print-glare seeds) the pre-change and banded builds export byte-identical
JPEGs from the same 4948x6596 fixture. On an iPhone 12 at 48 MP the single
grain submission fell from 822 ms to 91.5 ms (16 submissions), the total export
from 105.0 s to 110.6 s, and the largest remaining submission is
`spk_sep_fir_acc` at 196.9 ms. Evidence:
`Validation/2026-12-05-export-pause-and-diagnostics.json`.

`python3 Tools/check-export-interruption.py` gates the post-incident pause and
diagnostics contract in isolation. GPU admission closes at the `.inactive`
scene transition (before iOS backgrounds the app and the driver starts refusing
submissions): the engine's own gate refuses the next commit, the post-processor
checks immediately before its command buffer commit, and the renderer checks at
each band and output strip. A stopped export keeps its batch, requested options
and any file it already committed, and the page offers "继续导出"; a GPU
command-buffer failure (`Impacting Interactivity` or
`BackgroundExecutionNotPermitted`) keeps the batch and offers one smaller
target size per attempt instead of retrying automatically. A resume never
renders or saves an item PhotoKit already confirmed. Each attempt writes
`<export name>.memory.json` on success and
`<export name>.failure-<task id>.memory.json` on failure; schema 2 embeds the
task id, build/OS/device/thermal context, scene timeline, one record per GPU
submission (kernel label, dispatch count and threads, host commit time, wait
time, Metal GPU start/end, and the NSError domain/code on failure), the actual
render and output size, failures and interruptions. The negative control makes
the gate ignore the scene phase and must fail the closed-gate assertion.
`FILMSIM_GATE_CHECK=1 python3 Tools/check-full-export.py --platform mac ...`
closes admission from inside a real 4096x3072 developing render, asserts the
export cancels without publishing a file, asserts a refused submission was
recorded, then reopens admission and finishes the same photo. Evidence:
`Validation/2026-12-05-export-pause-and-diagnostics.json`.

## Photo-library RAW import

The app library displays newest `addedAt` first, independently of EXIF. Legacy
rows without the field retain nil and use reverse persisted append order;
edits/recovery never change a known addition time. A multi-photo PhotoKit
import is added back-to-front so the batch keeps the order the photos were
picked (first pick on top) instead of appearing reversed in the library.
PhotoKit selection uses the asset's library addition date (`addedDate`,
iOS 26+) descending — the order the system Photos library shows — with the
shooting date as the tie-break inside one addition second. Assets that report
no addition date fall back to their modification date and then their shooting
date instead of being buried at the end, and the unsorted fetch keeps its
original slot for thumbnail lookup.

`python3 Tools/check-library-order.py /absolute/path/to/real.dng` checks import
timestamps, old JSON, stable ties, original bytes and capture retry/recovery.
Three deliberately broken implementations must fail before production passes.
`MobilePhotoPickerOrderingRegression.swift` documents the metadata-only picker
gate: newest library addition first, the shooting date only as the tie-break
inside one addition second, and modification/shooting fallbacks for assets with
no addition date.

For real Simulator ordering gestures, copy a DNG to
`Documents/FilmSimLibraryOrderExperiment-<UUID>/Fixtures/source.dng` in the app
container. Use the existing UI runner with the matching
`--fixture-name FilmSimExportExperiment-<UUID>` and the methods
`testInternalAlbumNewestAddedFirstAcrossFiltersAndRelaunch` and
`testPhotoPickerNewestAddedFirstIgnoresShotAndEditDates`. The second test
**creates two Simulator Photos assets and content-edits only its own old test
asset**; it requires Photos read/write access. The two assets are added a
second apart and their creation/modification dates contradict that addition
order, so real cell coordinates and thumbnails prove the picker follows the
library's addition order. The normal app library fingerprint and source files
remain intact.

The import sheet uses a PhotoKit selection grid with progressive RAW badges,
a RAW filter and ordered selection of up to 100 photos. The initial index reads
asset IDs and dates. Visible cells request thumbnails of at most 512 pixels per
axis and resolve their resource metadata separately. The RAW filter checks
system RAW-album candidates first and covers remaining accessible assets while
the filter is open. The scene retains the fully authorized index across sheet
presentations and applies PhotoKit changes without discarding the first load.
`MobilePhotoAssetImporter` scans original
`.photo` and `.alternatePhoto` resources using a shared policy, streams the chosen
RAW resource to an owned temporary file, and validates its actual ImageIO type.
RAW transfer failure never retries the JPEG companion. When the asset has system
adjustments (`PHAsset.hasAdjustments`), the policy selects its rendered
`.fullSizePhoto` resource instead: Apple Intelligence clean-up and other Photos
edits exist only in that rendition, so importing the original would silently
drop them. Unadjusted assets keep the RAW/original policy. The caller removes
the temporary directory after `MobileLibrary.importFile` has copied the file.
Cell thumbnails request `.opportunistic + .current`, so the grid shows the edited
picture and the RAW badge describes the file import would actually bring; a
degraded delivery does not remove the request ticket. New assets with no fast derivative returned nil/3303 under
`.fastFormat`; the UI gate requires actual loaded UIImage values before it
accepts the RAW grid screenshot. A fresh four-asset run passed without probe
preheating. Detailed evidence is in `Validation/2026-11-05-photo-library-raw-import.json`.

The picker requests `.readWrite` authorization, supports `.limited`, provides the
system limited-selection manager and revalidates limited membership on reopening
or returning from Settings. The system picker is a fallback during loading or
when the custom picker cannot access the requested photos. It stages and checks
the delivered file representation before importing. `FilmSim/Info.plist` supplies the boolean
`PHPhotoLibraryPreventAutomaticLimitedAccessAlert`; Xcode merges generated bundle
metadata into it. File import and add-only export remain separate paths.

`MobilePhotoAssetImporterRegression.swift` documents the small injected-client
gate for resource order, RAW+JPEG roles, streaming, false extensions, interrupted
downloads, cancellation and cleanup. It neither prompts for Photos access nor
creates Photos assets. Its optional `FILMSIM_RAW_IMPORT_FIXTURE` path tests real
RAW bytes without demosaicing or constructing a full-file Data. It also accepts
multiple fixture paths as command-line arguments; run both ARW and DNG. The
completed extensionless download is sniffed first; only a declared RAW detected
as ambiguous TIFF is retried with an allowlisted RAW filename extension. Actual
RAW classification remains mandatory. The ARW gate rejects ordinary TIFF/JPEG/PNG
bytes even when named ARW and checks original/download SHA-256, not size alone.

For explicit DEBUG Simulator integration, copy one supported RAW and one JPEG into
`Documents/FilmSimPhotoImportExperiment-<name>/Fixtures`, grant Simulator Photos
access and launch with `--filmsim-photo-import-experiment <folder-name>`. This
**creates four real Simulator Photos assets**, with this run's UUID prefix: a RAW,
two actual RAW+JPEG pairs in opposite primary/alternate roles and a JPEG. It
compares each imported file's SHA-256 with its source and writes a manifest in
that isolated folder's `Results`. RAW assets also record their actual ImageIO
type, native dimensions and finite nonempty pixels from a bounded Metal RAW
decode. Resource filenames preserve the fixture's actual extension; historic
`singleDNG` / `dngPrimaryPair` manifest kind names remain for UI-test compatibility
and also represent ARW in those scenarios. The entry refuses a physical-device filesystem.
Its production picker button validates selected order and actual library RAW
metadata on temporary copies; it does not persist the app's photo database.
`Tools/check-editor-ui.py --photo-import-fixture-name <folder-name>` can run the
`testPhotoPickerRAWBadgesOriginalsAndOrder` and
`testImportSheetRecommendationAndLibraryRAW` methods. The latter also exercises
the normal root import and saves one named test RAW in the Simulator app library.

`testDeniedPhotoLibraryCanUseSystemPhotoPicker` runs against the isolated
Simulator with Photos access revoked, so the custom picker shows its denied
state and the system picker fallback tested is the real PHPicker:

```sh
xcrun simctl privacy <udid> revoke photos com.liyang.FilmSim
python3 Tools/check-editor-ui.py --udid <udid> \
  --fixture-name <FilmSimExportExperiment-name> \
  --photo-import-fixture-name <FilmSimPhotoImportExperiment-name> \
  --output /tmp/FilmSimPickerFallbackUI \
  --only testDeniedPhotoLibraryCanUseSystemPhotoPicker
xcrun simctl privacy <udid> grant photos com.liyang.FilmSim
```

The method rejects a system picker that leaves the custom sheet up, then checks
that Cancel restores the untouched FilmSim library and that picking one system
photo imports it without any Photos read grant. Simulator measurements for the
progressive first screen, incremental album changes and this fallback are in
[Validation/2026-12-04-photo-picker-progressive-loading.json](../Validation/2026-12-04-photo-picker-progressive-loading.json).

## Library deletion

The production library offers single-photo deletion through a context menu and
batch deletion through its selection toolbar. Confirmation is a centered system
alert with explicit Cancel/Delete actions. `MobileLibraryDeletion` limits removal
to matching UUID-owned original/thumbnail files and metadata; it does not delete
Photos assets, external import sources or existing exports. A durable quarantine
journal rolls back failures before the metadata commit and retries deferred
cleanup after commit. Library load and save recover pending transactions first.
The Session cancels and awaits its tracked autosave/flush task before entering
the same renderer actor used for persistence, preventing stale record revival.

`MobileLibraryDeletionRegression.swift` documents the isolated-filesystem gate
for batch/missing-file removal, unsafe paths and symlinks, real metadata-write
failure, rollback, interrupted recovery and committed cleanup. It never opens a
user library or Photos. DEBUG Simulator launch argument
`--filmsim-library-deletion-experiment FilmSimLibraryDeletionExperiment-<UUID>`
creates three synthetic fixtures and uses the real root, import, Session and
storage in that private directory. Invalid names and physical-device paths are
rejected. Its read-only audit checks persisted IDs/files plus hashes of external
fixtures and a protected export, and fingerprints the ordinary Simulator library.
UI methods `testLibrarySingleDeletionCancelCommitAndReload` and
`testLibraryBatchDeletionCancelCommitAndEmptyReload` cover Cancel, commit and
relaunch; `testLibraryErrorAndDeletionAlertsCoexist` checks that generic errors
still present correctly alongside deletion confirmation. Test code requires an
actual centered `app.alerts` element and a visible, usable Cancel button.

## Library and editor preview caches

`MobileThumbnailStore` keeps final-result JPEGs separate from import previews,
under `EditedThumbnails/<UUID>/<SHA256>.jpg`. The key covers the full edit,
source/shooting identity, conditional date-imprint timezone and an explicit
pipeline version. Bump that version when render maths, resources, catalog or
JPEG generation changes without a persisted-edit change. Each result is a
384 px sRGB JPEG from the final 1536 px preview pipeline, including geometry.
The editor keeps an edited JPEG at `EditorSnapshots/<UUID>/<SHA256>.jpg`
and a fixed source JPEG at `OriginalSnapshots/<UUID>/source-v1.jpg`, both
bounded to 1536 px. The source preview uses the complete stored frame with its
embedded orientation and as-shot white balance. Launch and foreground return
check original readability and the three cache files for every library row.
One worker repairs missing or invalid files, prioritizing the open photo and
visible cells when the editor and exporter are idle. It reuses an accepted
current canvas or exact-key editor snapshot for the small JPEG and suspends
work in the background or under memory pressure. Atomic publication retains
the last good revision until success. Committed deletion cleans derived files.

```sh
python3 Tools/check-thumbnail-store.py --output /tmp/FilmSimThumbnailStoreValidation.json
```

This isolated storage gate first proves three deliberate errors fail (missing
edit dependencies, corrupt-cache trust, premature pruning), then runs production
coverage for every encoded edit field, timezone, bounded JPEG validation,
publication interruptions, fixed source identity, both editor JPEGs, multiple
photos, safe deletion/rollback/recovery and unchanged originals/metadata. It
needs no camera, Photos access or RAW fixture.
The separate DEBUG Simulator `--filmsim-thumbnail-experiment
FilmSimThumbnailExperiment-<UUID>` uses `Fixtures/source.dng` in that named
Documents directory, the actual gallery and independent canvas pixel readback.
Its manifest/results remain isolated from the ordinary app library.
`testGalleryEditedThumbnailsMatchCanvasUndoRapidResetAndReload` first requires a
valid dedicated thumbnail before selecting the photo, then compares both JPEG
pixels and the actual clipped gallery tile with the current canvas reference.
It covers B&W/grade, undo, rapid changes, reset and disk reuse
before selection on relaunch (zero dedicated renders, unchanged hash/mtime).
`testThumbnailColdStartRepairsAllSizesAndKeepsOriginalFixed` starts with invalid
and missing caches while the gallery is unmounted, then checks cache recovery
and source JPEG stability across editing, undo, reset and relaunch.
Set `FILMSIM_THUMBNAIL_ORIGINAL_MUTANT=1` in the UI runner environment for the
expected-failure control: an untouched original is published at the correct
edited-cache key, which the pixel audit must reject. Use fresh isolated UUIDs
for the control and normal run. A gallery cell's accessibility frame is now the
cell itself: `PhotoThumbnail` bounds the aspect-fill image before clipping, so
neither the screenshot region nor the interactive region includes an overflow.
`assertLibraryCellsFitTheirColumns` pins that, because the old overflow let a
tap on a neighbour open the landscape photo that painted over it.

## Layout families (phone, Duo, iPad)

`--filmsim-layout phone|duo|ipad` forces the UI family for one launch, so each
layout can be exercised on any Simulator; the override changes the layout
policy only, not the device idiom, declared orientations or size classes.
Without it the family comes from the device model: `MobileLayoutResolver.duoModels` (currently `iPhone19,4`) selects
Duo, an `iPad…` machine identifier selects iPad, and every other model uses the
phone layout. It is never decided from `UIHingeInteraction`, which also reports
on ordinary iPhones, or from the window size class.

Orientation follows the same split: the generated Info.plist declares iPhone
portrait plus left/right landscape, and iPad all four interface orientations
(portrait, upside-down, landscape left/right) as App Store submission
requires. `MobileCameraOrientation` returns `.all` for iPad windows and never
forces an iPad scene back to portrait; the compact phone keeps portrait
unless a hinge or the editor needs landscape. The `--filmsim-layout`
override does not change these device orientation capabilities.

The layouts are split by file, not by a boolean inside one body; the feature
code is not split:

- `FilmSim/Views/Phone/` — phone presets and pane geometry.
- `FilmSim/Views/Duo/` — fold panes, gallery grid, occlusion regions, Duo presets
  and the hinge window observer.
- `FilmSim/Views/iPad/` — the third scheme, initially copied from the phone
  presets and pane geometry so it can diverge without touching either other
  folder.
- shared screens read only `LibraryLayoutPolicy` / `EditorLayoutPolicy` /
  `CameraLayoutPolicy` / `SheetLayoutPolicy` / `NavigationLayoutPolicy`
  values; they never query hinge, system-bar or device-family state.
- `Camera/`, `Model/`, `Rendering/`, `Storage/` and `Export/` are
  device-agnostic; the app root alone resolves the family and injects policies.

`python3 Tools/check-layout-boundary.py` enforces it (run it after touching a
view or a feature source): it fails on Duo APIs inside `Views/Phone/`, on
another scheme's types or policy presets inside `Views/Phone/`, `Views/Duo/`
or `Views/iPad/`, on reserved-region / system-bar / family / resolver /
concrete editor-pane references inside shared screens, and on any layout-
family, resolver or size-class reference in the feature layers. Family-only
files must live in their own folder. The checker also catches a re-introduced
`PhoneEditorPanes`/`DuoEditorPanes` ternary in a shared screen.

`python3 Tools/check-layout-families.py` compiles the Foundation-only
`MobileLayoutFamily.swift` resolver with a small Swift main and checks the
three device-model decisions plus the debug override (including that an
unknown or truncated override falls back to the model).

## Unmodified originals

`MobileOriginalExport` copies the stored source file into the run's
`Exports/<UUID>/` folder under the user's own filename, adding `-2`, `-3`, ...
when the same name appears twice, and never moves or re-encodes it. The session
then offers each copy to Photos: DNG/ProRAW and ordinary stills are saved, while
a RAW container Photos rejects stays in the app and is reported in the notice
and on the export records page. The action lives in the gallery long-press menu
and in the export sheet's "原片" section.

```sh
python3 Tools/check-original-export.py
```

Three negative controls must fail first: overwriting a same-named original,
moving the stored file instead of copying it, and exporting under the stored
UUID name. Production then covers the user filename, exact bytes, a retained
source and refused missing/empty sources. No render engine, Photos access or
RAW fixture is needed.

## Crop, film-edge editing and local preferences

Preview-only zoom uses `MobilePreviewViewport` and UIKit gestures on the Metal
view, with no Session edit/render request. The shader transforms a clipped quad
inside a drawable-sized viewport. The crop editor owns a separate viewport from
the ordinary editor. `PreviewViewportRegression.swift`
and `MobileCanvasRegression.swift` document the CPU geometry and independent
bilinear-reference GPU gates. The latter compiles the real shader at runtime
only within its standalone test, never within the shipped app.

The compact iPhone editor reuses `MobileCameraOrientation`'s scene lease to detect
physical landscape while the app window stays portrait. Full-screen mode swaps
axes and rotates the existing `MetalPhotoCanvas`; `AnyLayout` retains its
coordinator/zoom while the selected stage/tool stays in editor state. No new full-size
image is allocated. `finishedPreviewReady` gates the full-screen picture until the
finished preview for the open edit is available.
`testEditorLandscapeFullscreenKeepsZoomAndReturnsToTools` exercises real device
rotation, drawable pixels, coordinator identity, zoom and tool restoration. `editor-presentation-state` and coordinator UUID diagnostics
are DEBUG-only observations in the isolated editor experiment. The camera's
existing `testCameraPreviewKeepsPhysicalFrameAcrossGravity` is the shared-motion
integration gate.

`MobileHistogram.metal` is built into the default app library. Its model debounces


## Picture frame and personal signature (DEBUG/regression)

The mount is a value model plus a Core Graphics compositor; it never touches the
physical engine. Regression commands (run from the project root):

```sh
python3 Tools/check-picture-frames.py --output /tmp/FilmSimFrameModel.json
python3 Tools/check-frame-compositor.py --output /tmp/FilmSimFrameCompositor.json
python3 Tools/check-signature-store.py --output /tmp/FilmSimFrameSignatures.json
python3 Tools/check-frame-simulator.py --udid <booted-simulator-udid> \
  --output Validation/2026-12-06-picture-frames
```

`check-picture-frames.py` builds the four Foundation model files with a macOS
harness and checks the 20 stable preset identities, the design-unit reference
values (01 / 6000×4000 / 100% gives 912/876/1098 margins and a 7824×5974
canvas; 08 adds 792 on the right), the 180 aspect/margin scenarios, the
inner-long-edge solve (01 at 4096 gives 3141×2094 inner and 4095×3128 outer),
caption inherit/custom/hidden semantics, signature safe areas, legacy decode of
edits without `pictureFrame`, unknown-preset preservation and mount copy
semantics. Three deliberate mutations (wrong 08 extra column, unknown preset
falling back to 01, skipping signature digest validation) must fail before the
production model passes.

`check-frame-compositor.py` renders the 20 treatments headlessly on macOS and
requires: photoRect pixels untouched, 1/7/31/64-row strips byte-identical to
the full render, deterministic textures for identical inputs, resolved caption
and PNG-signature alpha/tint placement, and rgba8 / rgb16 packing. Its negative
controls break the photo clip, the strip row offset and the random seed.

`check-signature-store.py` covers PNG validation limits (20 MiB, 8192 px side,
32 MP), fake/corrupt/animated/fully transparent rejection, transparent-bound
trimming, content-addressed immutable assets, staged import, rename/replace,
removal tombstones, corrupt index recovery, path traversal and symlink refusal.

The simulator harness installs the Debug app, drops a synthetic photo into an
isolated `FilmSimFrameExperiment-<uuid>` Documents folder, launches
`--filmsim-frame-experiment <name>` and pulls `report.json` plus the rendered
PNGs. The experiment drives the real `MobileSession` and `MobileRenderer`:
it captures all 20 previews and the 01 60%/160% margins, verifies that a frame
change repaints without a new physical develop (render counters), checks the
histogram checksum on the base texture is identical before/after mounting,
exports 01/04/11 as PNG plus 01 as TIFF16, verifies the framed canvas size and
that the inner photo pixels match the unframed export of the same size, applies
text and transparent-PNG signatures (plus the missing-asset failure state),
covers all four output formats in sRGB / Display P3 / ProPhoto RGB (ICC name,
bit depth, orientation, canvas, decoration ink; PNG and TIFF16 additionally
compare photo pixels), exercises undo / no-frame compare / style-copy /
caption-only paste / reset / photo switching / original-file isolation, checks
persistence and cold-start frameBase repaint, checks the gallery thumbnail keeps
the whole framed canvas, verifies crop-then-mount re-layout and undo, exports a
6000×4000 source at the 4096 finished-canvas limit (documented 3141×2094 inner
and 4095×3128 canvas plus the memory report), and saves an editor screenshot of
the post-development 「裁剪与画框」 page, and verifies the eight embedded design-face
families (nine files, including the seal-only 崇羲篆体 and 说文解字) register
through Core Text and resolve the frame families to the original design faces
(or the embedded fallback, including CJK fallbacks, when a face is absent). No
Photos permission is requested and nothing is saved to the system library.

Known limits: the 16-bit bitmap context probe passes for sRGB on macOS;
Display P3 / Adobe RGB contexts exist but ProPhoto is not available at 16 bpc,
so the TIFF16 decoration layer may widen from 8 bits on platforms that refuse a
16-bit context (photo samples stay 16-bit). iOS Simulator/device 16-bit context
availability is reported by the simulator harness, not by the macOS headless
tests. The frame canvas is CPU-composited per row band, so very wide
full-resolution TIFF exports are bounded by strip memory and encoder limits
rather than by one full finished bitmap.

