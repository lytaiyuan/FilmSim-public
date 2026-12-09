# AGENTS.md — FilmSim

FilmSim is the standalone iOS photo app. Read `README.md`, `Tools/README.md` and `engine/PROVENANCE.md` before changing the relevant area. `Docs/camera-capture.md` describes the camera. The app and its C++ Metal engine build into one product. Engine sources and resources live under `engine/`; `engine/PROVENANCE.md` records their origin and the additions made for the iOS app.

Do not change measured film or paper profiles to conceal a rendering problem. Place scene adjustments, output headroom and final grading in the stages that own those decisions.

## Build and checks

From the project root, regenerate the Xcode project after adding or removing sources with `python3 Tools/gen-project.py`. Check the generated project with `python3 Tools/gen-project.py --check`. `python3 Tools/check-swift.py` typechecks production Swift against the iOS Simulator SDK.

An unsigned simulator build is:

```sh
xcodebuild -project FilmSim.xcodeproj -scheme FilmSim \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/FilmSimDerived CODE_SIGNING_ALLOWED=NO build
```

The build requires Xcode's Metal Toolchain. The resource phase compiles the iOS engine shaders with safe math and precise float functions. Consult `Tools/README.md` for targeted regression scripts, fixtures, Simulator setup and device-specific checks. Use the smallest relevant gate while implementing and run broader checks at integration boundaries. Report missing fixtures, skips and checks that could not run. A typecheck or unit test alone does not verify the running Metal canvas. For rendering, geometry or export changes, verify the affected preview, thumbnails, histogram and exported file as applicable, including crop and rotation. Use real Simulator or device checks where the behavior requires them.

## Collaboration

For Codex-supervised local ChatGPT desktop sessions, Codex defines bounded assignments and independently reviews and accepts them. Give DeepSeek Harness (`dsh`) first-pass write assignments in a separate scoped workspace, keep credentials out of inputs and logs, save NDJSON events and stderr, and check exit status and completed final reason. Rework in the same worker session when feasible. Codex may implement directly when authorization or a concrete tool or workspace blocker prevents delegation, or rework fails. Report worker packages, independent checks, outstanding checks and the reason for direct implementation. Follow the user's instructions and applicable permissions.
